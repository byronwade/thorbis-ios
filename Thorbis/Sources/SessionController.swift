import Foundation

struct SessionUser: Codable, Identifiable, Equatable {
    let id: String
    let name: String?
    let email: String?
    var emailVerified: Bool?
}

struct SessionOrganization: Codable, Identifiable, Equatable {
    let id: String
    let name: String
}

struct FeatureDecision: Codable, Equatable {
    let enabled: Bool
    let released: Bool
    let entitled: Bool
    let stage: String?
    let reason: String?
}

private struct SessionPayload: Decodable {
    struct Session: Decodable {
        let userId: String?
        let activeOrganizationId: String?
        let expiresAt: String
    }
    let user: SessionUser
    let session: Session
}

/// A collection the server answers questions about. Only the names of its fields are read here.
private struct CatalogResource: Decodable {
    private struct Field: Decodable { let id: String }
    private enum CodingKeys: String, CodingKey { case fields }

    let fieldIDs: [String]

    init(from decoder: Decoder) throws {
        let values = try? decoder.container(keyedBy: CodingKeys.self)
        let fields = try? values?.decodeIfPresent([Field].self, forKey: .fields)
        fieldIDs = fields?.map(\.id) ?? []
    }
}

private struct CatalogPayload: Decodable {
    struct Authority: Decodable {
        let actorId: String
        let organizationId: String
        let policyVersion: Int
        let generation: String
        let authorityExpiresAt: String?
    }
    let authority: Authority
    let authorityExpiresAt: String?
    let capabilities: [String]
    let resources: [CatalogResource]
    let views: [APIClient.EmptyResponse]

    var fieldIDs: Set<String> { Set(resources.flatMap(\.fieldIDs)) }
}

private struct FeaturesPayload: Decodable {
    let organizationId: String
    let evaluatedAt: String
    let features: [String: FeatureDecision]
}

/// What a revalidation compares. When any part (or the API origin) differs from what the session
/// holds, `authorityRevision` changes before the new authority is published, retiring work captured
/// under the old one, and reads the server refused under the old authority are asked again
/// (`APIClient.forgetRefusedReads`). An identical answer changes neither; only
/// `verificationRevision` ticks.
struct SessionAuthority: Equatable {
    let capabilities: Set<String>
    let features: [String: FeatureDecision]
    let policyVersion: Int?
    let generation: String?
}

private struct SessionValidationError: LocalizedError {
    let reason: String
    var errorDescription: String? { reason }
}

/// An explicit null token means confirmation is pending. A missing key (or
/// a successful HTML response) is not an account or a receipt for an email.
private struct RegistrationReply: Decodable {
    private enum CodingKeys: String, CodingKey { case user, token }
    private struct Account: Decodable { let id: String }
    let userID: String
    let needsConfirmation: Bool

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        let account = try data.decode(Account.self, forKey: .user)
        let token = try data.decode(String?.self, forKey: .token)
        guard !account.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              token?.isEmpty != true else {
            throw DecodingError.dataCorruptedError(forKey: .user, in: data,
                                                   debugDescription: "Incomplete account response.")
        }
        userID = account.id
        needsConfirmation = token == nil
    }
}

/// Owns the authenticated actor and one active workspace. Every transition retires its
/// old generation before network work, so late responses cannot republish old authority.
@MainActor
final class SessionController: ObservableObject {
    private static let explicitSignOutKey = "thorbis.session.explicitlySignedOut"
    enum Phase: Equatable {
        case restoring
        case signedOut
        case choosingWorkspace
        case noWorkspace
        case ready
        case failed
    }

    @Published private(set) var phase: Phase = .restoring
    @Published private(set) var user: SessionUser?
    @Published private(set) var organizations: [SessionOrganization] = []
    @Published private(set) var activeOrganization: SessionOrganization?
    @Published private(set) var capabilities: Set<String> = []
    @Published private(set) var features: [String: FeatureDecision] = [:]
    /// The fields the connected server says it keeps ("invoices.due_date"), from the catalogue read
    /// that also carries the capabilities. A capability can be older than the route it is for, so
    /// this is how a step is left out while the server has no way to do it. Empty until a check is
    /// answered, and on a session opened from the saved copy with no signal.
    @Published private(set) var serverFields: Set<String> = []
    /// Companies the server said can't take cards, each with its sentence (CardPayments).
    @Published var cardPaymentsOff: [String: String] = [:]
    @Published private(set) var error: String?
    /// The server could not be reached at the last check; cached authority and data are in use.
    @Published private(set) var isOffline = false
    /// Policy version of the verified authority; offline command envelopes carry it.
    private(set) var policyVersion: Int?
    private(set) var authorityGeneration: String?
    private var authorityOrigin: String?

    var priceBookAuthority: PriceBookAuthority? {
        guard can("pricebook.view", feature: "price_book"), let actor = user?.id,
              let policyVersion, policyVersion > 0, let authorityGeneration, !authorityGeneration.isEmpty,
              let authorityOrigin, authorityOrigin == api.normalizedOrigin else { return nil }
        return PriceBookAuthority(actorID: actor, policyVersion: policyVersion,
                                  generation: authorityGeneration, revision: authorityRevision)
    }

    /// Changes before new authority is published: on sign-in, restore, a workspace switch and offline
    /// adoption, and when a revalidation finds different capabilities, features, policy version,
    /// authority generation or API origin (even at the same policy version). An identical revalidation
    /// keeps it, so open work survives a foreground or reconnect check. Work captured under it must
    /// stop or reauthorize when it changes. Visible per-job records (media, files) key on
    /// `recheckRevision`; reloads that should follow every answered check use `verificationRevision`.
    @Published private(set) var authorityRevision = UUID() {
        didSet {
            recheckRevision = UUID()
            ScopedRecordFavorites.shared.retireSession(generation: generation, authority: oldValue)
        }
    }
    /// Changes with `authorityRevision` and, before new authority is published, on every revalidation
    /// the server answers, even an identical one. Which jobs a person is assigned to is not part of the
    /// compared authority, so surfaces that show per-job records the server authorizes one by one
    /// (visible media and files, a customer's record lists) key on this to re-check access on every
    /// foreground and reconnect, as they always have.
    @Published private(set) var recheckRevision = UUID()
    /// Ticks after every check the server answered: each successful `revalidate()` (scene active,
    /// reconnect, offline backoff, saved-copy fallback) and each authority load. It means only "the
    /// server confirmed this session again", never "access changed". Reload data on it (`.task(id:)`,
    /// freshness windows); never capture it to guard or retire in-flight work: that is `authorityRevision`.
    @Published private(set) var verificationRevision = UUID()
    private(set) var generation = UUID() {
        didSet { ScopedRecordFavorites.shared.retireSession(generation: oldValue, authority: authorityRevision) }
    }
    var onInvalidate: (() -> Void)?
    /// Called as soon as an authoritative answer retires access to saved job details.
    var onJobAuthorityRevoked: (() -> Void)?
    /// Non-nil only after actor and workspace authority are verified. A nil pair
    /// retires session-owned drafts; ordinary foreground revalidation does not.
    var onVerifiedIdentity: ((_ actorID: String?, _ organizationID: String?) -> Void)?
    /// Explicit sign-out only: device copies of work (cache, unsent changes) are deleted.
    var onSignedOut: (() -> Void)?
    /// After this person left a company for good: its copies and unsent work on this phone go.
    var onLeftCompany: ((_ actorID: String, _ organizationID: String) -> Void)?
    /// Said once after leaving a company, over whichever screen opens next.
    @Published var leftCompany: LeftCompanyNotice?
    /// Said once after the company on screen had to be opened again (`CompanyMismatch`).
    @Published var reopenedCompany: ReopenedCompanyNotice?
    /// One reopening at a time: every change refused meanwhile waits for the same answer.
    private var reopening: Task<CompanyReopening, Never>?
    private var lastReopened: Date?
    /// Awaited before sign-out or a workspace switch, while the session still authorizes requests.
    var onWillUnbindDevice: (() async -> Void)?

    /// Whether the workspace has a feature on, independent of a capability.
    func isFeatureOn(_ feature: String) -> Bool {
        guard let decision = features[feature] else { return false }
        return decision.enabled && decision.released && decision.entitled
    }

    private let api: APIClient
    private let defaults: UserDefaults
    private var sessionDeadline: Date?
    private var authorityDeadline: Date?
    private var expiryTask: Task<Void, Never>?
    /// The sign-in ended while an account deletion was under way. The server doesn't say why it
    /// ended, so the login screen says only that, and the phone's unsent work stays until the
    /// person clears it or signs in (`AccountDeletionWatch`).
    @Published private(set) var deletionMayBeDone = false
    /// True while sign-out runs, so the waiting screen says "Signing out" instead of "Opening".
    @Published private(set) var signingOut = false
    private var revalidation: UUID?
    private let snapshots: SessionSnapshotStoring

    init(api: APIClient, defaults: UserDefaults = .standard, snapshots: SessionSnapshotStoring? = nil) {
        self.api = api
        self.defaults = defaults
        self.snapshots = snapshots ?? (defaults == .standard ? KeychainSessionSnapshotStore.shared : MemorySessionSnapshotStore())
        api.onUnauthorized = { [weak self] in self?.invalidateUnauthorizedSession() }
        api.onOrganizationChanged = { [weak self] in await self?.reopenCompany() ?? .moved }
    }

    func can(_ capability: String, feature: String? = nil) -> Bool {
        guard phase == .ready,
              let sessionDeadline, Date() < sessionDeadline,
              authorityDeadline.map({ Date() < $0 }) ?? true,
              capabilities.contains(capability)
        else { return false }
        guard let feature else { return true }
        guard let decision = features[feature] else { return false }
        return decision.enabled && decision.released && decision.entitled
    }

    func can(capability: String, feature: String? = nil) -> Bool {
        can(capability, feature: feature)
    }

    /// Paper 65B: after the server saved a new name, show it everywhere without a full restore.
    func applySavedName(_ name: String) {
        guard let current = user else { return }
        user = SessionUser(id: current.id, name: name, email: current.email, emailVerified: current.emailVerified)
    }

    func restore() async {
        guard !signingOut else { return }
        let requestGeneration = invalidate(next: .restoring)
        if defaults.bool(forKey: Self.explicitSignOutKey) {
            api.clearSessionCookies()
            deletionMayBeDone = AccountDeletionWatch.mayBeDone(defaults: defaults)
            phase = .signedOut
            onVerifiedIdentity?(nil, nil)
            return
        }
        await loadSession(generation: requestGeneration)
    }

    /// A foreground or reconnect check keeps the user's place when access is unchanged.
    /// Losing signal cannot override a denial already received during this check.
    func revalidate() async {
        guard !signingOut else { return }
        guard phase == .ready, let currentUser = user, let currentOrganization = activeOrganization else {
            if phase == .failed || phase == .restoring { await restore() }
            return
        }
        let token = UUID()
        revalidation = token
        let sessionGeneration = generation
        do {
            let payload: SessionPayload? = try await api.send("GET", "/api/auth/get-session", authed: false)
            guard revalidation == token, generation == sessionGeneration, phase == .ready else { return }
            guard let payload, payload.user.id == currentUser.id,
                  payload.session.userId.map({ $0 == currentUser.id }) ?? true,
                  payload.session.activeOrganizationId == currentOrganization.id,
                  let sessionExpiry = Self.date(payload.session.expiresAt), Date() < sessionExpiry
            else { await restoreWithoutOldAuthority(); return }
            let catalog: CatalogPayload = try await api.send("GET", "/v1/query/catalog", authed: false)
            guard revalidation == token, generation == sessionGeneration, phase == .ready else { return }
            let binding = catalog.authority
            guard binding.actorId == currentUser.id, binding.organizationId == currentOrganization.id,
                  binding.policyVersion > 0, !binding.generation.isEmpty,
                  Set(catalog.capabilities).count == catalog.capabilities.count,
                  catalog.capabilities.allSatisfy({ !$0.isEmpty })
            else { await restoreWithoutOldAuthority(); return }
            var authorityExpiry: Date?
            if let raw = catalog.authorityExpiresAt ?? binding.authorityExpiresAt {
                guard let parsed = Self.date(raw), Date() < parsed else { await restoreWithoutOldAuthority(); return }
                authorityExpiry = parsed
            }
            let retiredJobs = applyCatalogRemovals(catalog)
            let exposure: FeaturesPayload = try await api.send("GET", "/v1/features", authed: false)
            guard revalidation == token, generation == sessionGeneration, phase == .ready else { return }
            guard exposure.organizationId == currentOrganization.id else { await restoreWithoutOldAuthority(); return }
            let held = SessionAuthority(capabilities: capabilities, features: features,
                                        policyVersion: policyVersion, generation: authorityGeneration)
            let fresh = SessionAuthority(capabilities: Set(catalog.capabilities), features: exposure.features,
                                         policyVersion: binding.policyVersion, generation: binding.generation)
            // An identical answer keeps the revision, so a foreground or reconnect check leaves open
            // work (a customer's approval, an open document, a held create) as it was.
            if held != fresh || authorityOrigin != api.normalizedOrigin {
                api.forgetRefusedReads()
                // Changed before the new authority is published, so work captured under the old one retires.
                authorityRevision = UUID()
            } else {
                // Per-job records (media, a customer's lists) are re-checked on every answered check.
                recheckRevision = UUID()
            }
            capabilities = Set(catalog.capabilities)
            features = exposure.features
            serverFields = catalog.fieldIDs
            sessionDeadline = sessionExpiry
            authorityDeadline = authorityExpiry
            policyVersion = binding.policyVersion
            authorityGeneration = binding.generation
            authorityOrigin = api.normalizedOrigin
            if !retiredJobs, !can("job.view", feature: "jobs") { onJobAuthorityRevoked?() }
            isOffline = false
            expiryTask?.cancel()
            scheduleExpiry(generation: sessionGeneration, deadline: min(sessionExpiry, authorityExpiry ?? sessionExpiry))
            saveSnapshot()
            // Last, so a subscriber sees the whole verified state it announces.
            verificationRevision = UUID()
        } catch is CancellationError {
        } catch {
            guard revalidation == token, generation == sessionGeneration, phase == .ready else { return }
            // Unreachable or failing server: keep working on the verified session until its own deadlines.
            if error.isTransientServerFailure { isOffline = true }
            else if Self.accessDenied(error) { await restoreWithoutOldAuthority() }
            else { await restore() }
        }
    }

    /// The live answer already ruled out the saved session or workspace. If signal drops
    /// on the next read, restore must not reopen the very copy the server rejected.
    private func restoreWithoutOldAuthority() async {
        forgetDeniedAccess()
        await restore()
    }

    private static func accessDenied(_ failure: Error) -> Bool {
        let status = (failure as? Problem)?.status
        return status == 401 || status == 403
    }

    private func forgetDeniedAccess() {
        let hadJobs = capabilities.contains("job.view") || snapshots.load()?.capabilities.contains("job.view") == true
        snapshots.clear()
        if hadJobs { onJobAuthorityRevoked?() }
    }

    /// The next read can fail or be cancelled. Remove revoked rights before it starts,
    /// and wait for the complete features response before granting or saving new ones.
    private func applyCatalogRemovals(_ catalog: CatalogPayload) -> Bool {
        let allowed = Set(catalog.capabilities)
        var retiredJobs = false
        if let saved = snapshots.load(),
           saved.user.id != catalog.authority.actorId || saved.organization.id != catalog.authority.organizationId
            || !Set(saved.capabilities).isSubset(of: allowed) {
            retiredJobs = saved.capabilities.contains("job.view") && !allowed.contains("job.view")
            snapshots.clear()
        }
        if phase == .ready, !capabilities.isSubset(of: allowed) {
            retiredJobs = retiredJobs || (capabilities.contains("job.view") && !allowed.contains("job.view"))
            authorityRevision = UUID()
            capabilities.formIntersection(allowed)
        }
        if retiredJobs { onJobAuthorityRevoked?() }
        return retiredJobs
    }

    private func saveSnapshot() {
        guard phase == .ready, let user, let activeOrganization, let sessionDeadline, let policyVersion else { return }
        snapshots.save(SessionSnapshot(user: user, organization: activeOrganization, organizations: organizations,
                                       capabilities: capabilities.sorted(), features: features, policyVersion: policyVersion,
                                       sessionDeadline: sessionDeadline, authorityDeadline: authorityDeadline,
                                       authorityGeneration: authorityGeneration, authorityOrigin: authorityOrigin))
    }

    /// Cold launch with no signal: adopt the last verified authority if it has not expired.
    private func adoptSnapshot(generation requestGeneration: UUID) -> Bool {
        guard generation == requestGeneration, let snapshot = snapshots.load(),
              Date() < snapshot.sessionDeadline, snapshot.authorityDeadline.map({ Date() < $0 }) ?? true
        else { return false }
        authorityRevision = UUID()
        user = snapshot.user
        organizations = snapshot.organizations
        activeOrganization = snapshot.organization
        capabilities = Set(snapshot.capabilities)
        features = snapshot.features
        serverFields = []
        sessionDeadline = snapshot.sessionDeadline
        authorityDeadline = snapshot.authorityDeadline
        policyVersion = snapshot.policyVersion
        authorityGeneration = snapshot.authorityOrigin == api.normalizedOrigin ? snapshot.authorityGeneration : nil
        authorityOrigin = authorityGeneration == nil ? nil : snapshot.authorityOrigin
        api.auth = .session
        api.displayName = snapshot.user.name ?? snapshot.user.email ?? ""
        api.openOrganization = (snapshot.organization.id, snapshot.organization.name)
        error = nil
        isOffline = true
        phase = .ready
        if !can("job.view", feature: "jobs") { onJobAuthorityRevoked?() }
        onVerifiedIdentity?(snapshot.user.id, snapshot.organization.id)
        scheduleExpiry(generation: requestGeneration,
                       deadline: min(snapshot.sessionDeadline, snapshot.authorityDeadline ?? snapshot.sessionDeadline))
        return true
    }

    func signIn(email: String, password: String) async {
        guard !signingOut else { return }
        let requestGeneration = invalidate(next: .signedOut)
        defaults.set(true, forKey: Self.explicitSignOutKey)
        api.clearSessionCookies()
        do {
            struct Credentials: Encodable { let email: String; let password: String }
            let _: APIClient.EmptyResponse = try await api.send(
                "POST", "/api/auth/sign-in/email",
                body: Credentials(email: email, password: password), authed: false
            )
            guard generation == requestGeneration else { return }
            await loadSession(generation: requestGeneration)
            finishLogin(generation: requestGeneration)
        } catch {
            guard generation == requestGeneration else { return }
            if let problem = error as? Problem, (problem.code ?? problem.title) == "EMAIL_NOT_VERIFIED" {
                confirmationEmail = email
                return
            }
            fail(error, generation: requestGeneration)
        }
    }

    /// Held only in memory until the next identity change. Safari may confirm
    /// the address, but its cookies never stand in for this phone's session.
    @Published private(set) var confirmationEmail: String?

    /// Hosts requiring verification deliberately return no session. A previous
    /// host can still issue a session immediately, which must match the new user.
    @discardableResult
    func signUp(name: String, email: String, password: String, invitationID: String? = nil) async -> NameProblem? {
        guard !signingOut else { return nil }
        let requestGeneration = invalidate(next: .signedOut)
        defaults.set(true, forKey: Self.explicitSignOutKey)
        api.clearSessionCookies()
        do {
            struct Registration: Encodable {
                let name: String
                let email: String
                let password: String
                let callbackURL: String
            }
            let reply: RegistrationReply = try await api.send(
                "POST", "/api/auth/sign-up/email",
                body: Registration(name: name, email: email, password: password,
                                   callbackURL: InvitationLink.verificationCallback(for: invitationID)),
                authed: false
            )
            guard generation == requestGeneration else { return nil }
            if reply.needsConfirmation {
                confirmationEmail = email
                return nil
            }
            await loadSession(generation: requestGeneration, expectedUser: reply.userID)
            finishLogin(generation: requestGeneration)
        } catch {
            guard generation == requestGeneration else { return nil }
            if let problem = error as? Problem,
               (problem.code ?? problem.title)?.hasPrefix("USER_ALREADY_EXISTS") == true {
                // Older hosts returned an explicit conflict. Give everyone the
                // same next steps, including a way to log in or ask for a link.
                confirmationEmail = email
                return nil
            }
            let refused = (error as? Problem)?.nameRefusal(.person)
            fail(error, generation: requestGeneration)
            return refused
        }
        return nil
    }

    private func finishLogin(generation requestGeneration: UUID) {
        guard generation == requestGeneration else { return }
        if phase == .ready || phase == .choosingWorkspace || phase == .noWorkspace {
            defaults.set(false, forKey: Self.explicitSignOutKey)
        } else if phase == .signedOut {
            fail(SessionValidationError(reason: "We couldn’t keep you signed in. Try logging in again."),
                 generation: requestGeneration)
        }
    }

    /// A lost activation or a relaunch must not strand a new owner. Only the
    /// original account, company and service may pick up this setup intent.
    private static let pendingSetupKey = "thorbis.onboarding.pendingSetup"
    @Published private(set) var startBusinessSetup = false

    private func pendingSetupMatches(actor: String, company: String) -> Bool {
        let pending = defaults.stringArray(forKey: Self.pendingSetupKey)
        guard let origin = api.normalizedOrigin else { return false }
        return pending == [origin, actor, company]
    }

    func consumeBusinessSetup() -> Bool {
        guard startBusinessSetup, phase == .ready, let actor = user?.id,
              let company = activeOrganization?.id, pendingSetupMatches(actor: actor, company: company),
              can("organization.settings.edit") else { return false }
        startBusinessSetup = false
        defaults.removeObject(forKey: Self.pendingSetupKey)
        return true
    }

    private struct NewCompany: Encodable {
        let name: String
        let slug: String
        let keepCurrentActiveOrganization = true
    }

    private var pendingCompany: NewCompany?
    private var creatingCompany = false

    /// Keep a stable slug until the server confirms the outcome. A phone can go
    /// offline after the transaction commits but before the response arrives.
    func createCompany(name: String) async throws {
        guard !signingOut, let account = user?.id else {
            throw Problem(title: nil, status: nil, detail: "Sign in again to create a company.")
        }
        guard !creatingCompany else { return }
        let requestGeneration = generation
        creatingCompany = true
        defer { if generation == requestGeneration { creatingCompany = false } }

        if pendingCompany != nil || phase == .noWorkspace {
            // The confirmation link can finish setup in Safari while this
            // phone still shows the first-company form. Recheck before writing.
            struct Membership: Decodable { let id: String; let name: String; let slug: String? }
            let current: [Membership] = try await api.send(
                "GET", "/api/auth/organization/list", authed: false, requireFresh: true
            )
            guard generation == requestGeneration, !signingOut, user?.id == account else { throw CancellationError() }
            guard Set(current.map(\.id)).count == current.count,
                  current.allSatisfy({ !$0.id.isEmpty && !$0.name.isEmpty }) else {
                throw SessionValidationError(reason: "We couldn’t check your companies. Try again.")
            }
            if let pendingCompany, let match = current.first(where: { $0.slug == pendingCompany.slug }) {
                try await openNewCompany(SessionOrganization(id: match.id, name: match.name))
                return
            }
            if phase == .noWorkspace, let first = current.first {
                organizations = current.map { SessionOrganization(id: $0.id, name: $0.name) }
                pendingCompany = nil
                if current.count == 1 {
                    await selectOrganization(id: first.id)
                } else {
                    phase = .choosingWorkspace
                }
                return
            }
        }

        let request = pendingCompany.flatMap { $0.name == name ? $0 : nil }
            ?? NewCompany(name: name, slug: CompanySlug.make(from: name))
        pendingCompany = request
        let created: SessionOrganization
        do {
            created = try await api.send("POST", "/api/auth/organization/create", body: request, authed: false)
        } catch {
            // A definite refusal can be corrected immediately. Leave uncertain
            // outcomes for the membership check on the next tap.
            if generation == requestGeneration, let problem = error as? Problem,
               user?.emailVerified == false, problem.status == 403,
               ["YOU_ARE_NOT_ALLOWED_TO_CREATE_A_NEW_ORGANIZATION", "EMAIL_NOT_VERIFIED"]
                .contains(problem.code ?? problem.title ?? "") {
                confirmationEmail = user?.email
            }
            if generation == requestGeneration, let status = (error as? Problem)?.status,
               [400, 401, 403, 422].contains(status) {
                pendingCompany = nil
            }
            throw error
        }
        guard generation == requestGeneration, !signingOut, user?.id == account else { throw CancellationError() }
        try await openNewCompany(created)
    }

    private func openNewCompany(_ created: SessionOrganization) async throws {
        guard !created.id.isEmpty, !created.name.isEmpty else {
            throw Problem(title: nil, status: nil, detail: "We couldn’t confirm your company. Try again.")
        }
        if !organizations.contains(where: { $0.id == created.id }) { organizations.append(created) }
        if let account = user?.id, let origin = api.normalizedOrigin {
            defaults.set([origin, account, created.id], forKey: Self.pendingSetupKey)
        }
        await selectOrganization(id: created.id)
    }

    func selectOrganization(id: String) async {
        guard !signingOut else { return }
        guard organizations.contains(where: { $0.id == id }), let account = user?.id else {
            error = "That workspace is unavailable."
            return
        }
        let knownOrganizations = organizations
        let oldGeneration = generation
        // Notifications for the old workspace stop before the switch.
        await onWillUnbindDevice?()
        guard !signingOut, generation == oldGeneration, user?.id == account else { return }
        snapshots.clear()
        // The widgets drop the old workspace's jobs before the new one writes its own.
        TodaySnapshot.clear()
        let requestGeneration = invalidate(next: .restoring)
        do {
            struct Selection: Encodable { let organizationId: String }
            let _: APIClient.EmptyResponse = try await api.send(
                "POST", "/api/auth/organization/set-active",
                body: Selection(organizationId: id), authed: false
            )
            guard generation == requestGeneration else { return }
            await loadSession(generation: requestGeneration, expectedUser: account, expectedOrganization: id,
                              knownOrganizations: knownOrganizations)
        } catch {
            fail(error, generation: requestGeneration)
        }
    }

    /// The server said this sign-in has another company open than the one on screen. The person is
    /// working in the one on screen, so it is opened again, access and lists are read again, and the
    /// screens, drafts and queued work stay as they are.
    private func reopenCompany() async -> CompanyReopening {
        if let reopening { return await reopening.value }
        let run = Task { await openShownCompanyAgain() }
        reopening = run
        defer { reopening = nil }
        return await run.value
    }

    private func openShownCompanyAgain() async -> CompanyReopening {
        guard !signingOut, phase == .ready, let company = activeOrganization else { return .moved }
        if let lastReopened {
            let since = Date().timeIntervalSince(lastReopened)
            // Sent just before it was opened again: it only has to go once more.
            if since < 5 { return .opened }
            // Refused again after that: something else is wrong, so there is no second round.
            if since < 60 { return .unanswered(company: company.name) }
        }
        let sessionGeneration = generation
        do {
            struct Selection: Encodable { let organizationId: String }
            let _: APIClient.EmptyResponse = try await api.send(
                "POST", "/api/auth/organization/set-active",
                body: Selection(organizationId: company.id), authed: false
            )
        } catch {
            guard generation == sessionGeneration else { return .moved }
            if error.isConnectivityFailure { return .noSignal }
            if error is CancellationError || error.isTransientServerFailure { return .unanswered(company: company.name) }
            // No longer a member there: open what the server says this person has.
            await restore()
            return .moved
        }
        guard generation == sessionGeneration else { return .moved }
        lastReopened = Date()
        await revalidate()
        guard generation == sessionGeneration, phase == .ready else { return .moved }
        reopenedCompany = ReopenedCompanyNotice(company: company.name)
        return .opened
    }

    /// Ends this person's place in the open company, then opens their other company, the picker, or
    /// the screen for people with none. A refusal or a lost answer throws and changes nothing here.
    func leaveCompany(_ organizationID: String) async throws {
        guard !signingOut, phase == .ready, let actor = user, let company = activeOrganization, company.id == organizationID else {
            throw Problem(title: nil, status: nil, detail: "You switched to another company. Open this page again.")
        }
        let left = try await api.leaveCompany(organizationID: company.id)
        // The server has already let go of this company on every device, this one included.
        snapshots.clear()
        TodaySnapshot.clear()
        onLeftCompany?(actor.id, company.id)
        await restore()
        leftCompany = LeftCompanyNotice(company: company.name, releasedVisits: left.releasedVisits)
    }

    func signOut() async {
        guard !signingOut else { return }
        signingOut = true
        defer { signingOut = false }
        await onWillUnbindDevice?()
        defaults.set(true, forKey: Self.explicitSignOutKey)
        AccountDeletionWatch.stop(defaults: defaults)
        deletionMayBeDone = false
        snapshots.clear()
        defaults.removeObject(forKey: Self.pendingSetupKey)
        PriceBookCatalog.shared.clear()
        onSignedOut?()
        onVerifiedIdentity?(nil, nil)
        let requestGeneration = invalidate(next: .restoring)
        do {
            let _: APIClient.EmptyResponse = try await api.send(
                "POST", "/api/auth/sign-out", body: [String: String](), authed: false
            )
        } catch {
            // Local access stays revoked even if the server is unavailable.
        }
        guard generation == requestGeneration else { return }
        api.clearSessionCookies()
        phase = .signedOut
    }

    private func invalidateUnauthorizedSession() {
        guard !signingOut, phase == .ready else { return }
        defaults.set(true, forKey: Self.explicitSignOutKey)
        snapshots.clear()
        invalidate(next: .failed)
        api.clearSessionCookies()
        // The Home and Lock Screen widgets stop showing customers once the session is gone.
        TodaySnapshot.clear()
        deletionMayBeDone = AccountDeletionWatch.signInEnded(defaults: defaults)
        error = deletionMayBeDone ? nil : "Your session expired. Sign in again."
    }

    /// The person whose account may be gone chose to clear this phone, as signing out would have.
    func clearAfterDeletion() {
        guard deletionMayBeDone, user == nil, !signingOut else { return }
        defaults.set(true, forKey: Self.explicitSignOutKey)
        AccountDeletionWatch.stop(defaults: defaults)
        deletionMayBeDone = false
        snapshots.clear()
        PriceBookCatalog.shared.clear()
        onSignedOut?()
    }

    @discardableResult
    private func invalidate(next: Phase) -> UUID {
        authorityRevision = UUID()
        generation = UUID()
        revalidation = nil
        isOffline = false
        policyVersion = nil
        authorityGeneration = nil
        authorityOrigin = nil
        api.invalidateRequests()
        expiryTask?.cancel()
        expiryTask = nil
        sessionDeadline = nil
        authorityDeadline = nil
        capabilities = []
        features = [:]
        serverFields = []
        cardPaymentsOff = [:]
        activeOrganization = nil
        organizations = []
        user = nil
        confirmationEmail = nil
        pendingCompany = nil
        creatingCompany = false
        startBusinessSetup = false
        error = nil
        api.auth = .none
        api.displayName = ""
        api.openOrganization = nil
        lastReopened = nil
        reopenedCompany = nil
        phase = next
        onInvalidate?()
        if next == .signedOut || next == .failed { onVerifiedIdentity?(nil, nil) }
        return generation
    }

    private func loadSession(generation requestGeneration: UUID,
                             expectedUser: String? = nil,
                             expectedOrganization: String? = nil,
                             knownOrganizations: [SessionOrganization]? = nil) async {
        do {
            let payload: SessionPayload? = try await api.send(
                "GET", "/api/auth/get-session", authed: false
            )
            guard generation == requestGeneration else { return }
            guard let payload else {
                // The server says this session is gone: the offline copy must not reopen it.
                snapshots.clear()
                phase = .signedOut
                onVerifiedIdentity?(nil, nil)
                deletionMayBeDone = AccountDeletionWatch.signInEnded(defaults: defaults)
                return
            }
            AccountDeletionWatch.signedIn(userID: payload.user.id, defaults: defaults)
            deletionMayBeDone = false
            guard !payload.user.id.isEmpty,
                  expectedUser.map({ $0 == payload.user.id }) ?? true,
                  payload.session.userId.map({ $0 == payload.user.id }) ?? true,
                  let sessionExpiry = Self.date(payload.session.expiresAt)
            else { throw SessionValidationError(reason: "Invalid session identity.") }
            guard Date() < sessionExpiry else {
                snapshots.clear()
                phase = .signedOut
                onVerifiedIdentity?(nil, nil)
                return
            }
            let memberships: [SessionOrganization]
            if let knownOrganizations {
                memberships = knownOrganizations
            } else {
                do {
                    memberships = try await api.send("GET", "/api/auth/organization/list", authed: false)
                } catch {
                    // The server has just said whose session this is and which company it has open.
                    // When that is not the offline copy's account and company, and the list cannot be
                    // read to show the person still belongs there, the copy is forgotten. Otherwise
                    // `fail` below, or the next launch without signal, would reopen a company the
                    // person was removed from (removal nulls the active company).
                    if generation == requestGeneration, let held = snapshots.load(),
                       held.user.id != payload.user.id || held.organization.id != payload.session.activeOrganizationId {
                        snapshots.clear()
                    }
                    throw error
                }
                guard generation == requestGeneration else { return }
            }
            guard Set(memberships.map(\.id)).count == memberships.count,
                  memberships.allSatisfy({ !$0.id.isEmpty && !$0.name.isEmpty })
            else { throw SessionValidationError(reason: "Invalid workspace list.") }
            // A removed member's sessions come back with no active company (the server nulls it), so
            // the offline copy is forgotten here, before the no-workspace and picker paths, whenever
            // it names another account or a company this account no longer belongs to. Otherwise a
            // later launch without signal would reopen the company the person was removed from.
            if let held = snapshots.load(),
               held.user.id != payload.user.id || !memberships.contains(where: { $0.id == held.organization.id }) {
                snapshots.clear()
            }
            user = payload.user
            organizations = memberships
            sessionDeadline = sessionExpiry
            if memberships.isEmpty {
                phase = .noWorkspace
                onVerifiedIdentity?(nil, nil)
                return
            }
            if let expectedOrganization, payload.session.activeOrganizationId != expectedOrganization {
                throw SessionValidationError(reason: "Workspace activation was not confirmed.")
            }
            guard let activeId = payload.session.activeOrganizationId else {
                if memberships.count == 1 {
                    await activateOnlyOrganization(memberships[0].id, generation: requestGeneration,
                                                   memberships: memberships)
                } else {
                    phase = .choosingWorkspace
                    onVerifiedIdentity?(nil, nil)
                }
                return
            }
            guard let active = memberships.first(where: { $0.id == activeId }) else {
                throw SessionValidationError(reason: "Active workspace is not a membership.")
            }
            await loadAuthority(for: payload.user, organization: active,
                                sessionExpiry: sessionExpiry, generation: requestGeneration)
        } catch {
            fail(error, generation: requestGeneration)
        }
    }

    private func activateOnlyOrganization(_ id: String, generation requestGeneration: UUID,
                                          memberships: [SessionOrganization]) async {
        do {
            struct Selection: Encodable { let organizationId: String }
            let _: APIClient.EmptyResponse = try await api.send(
                "POST", "/api/auth/organization/set-active",
                body: Selection(organizationId: id), authed: false
            )
            guard generation == requestGeneration else { return }
            await loadSession(generation: requestGeneration, expectedUser: user?.id, expectedOrganization: id,
                              knownOrganizations: memberships)
        } catch {
            fail(error, generation: requestGeneration)
        }
    }

    private func loadAuthority(for actor: SessionUser, organization: SessionOrganization,
                               sessionExpiry: Date, generation requestGeneration: UUID) async {
        do {
            let catalog: CatalogPayload = try await api.send("GET", "/v1/query/catalog", authed: false)
            guard generation == requestGeneration else { return }
            let binding = catalog.authority
            guard binding.actorId == actor.id, binding.organizationId == organization.id,
                  binding.policyVersion > 0, !binding.generation.isEmpty,
                  Set(catalog.capabilities).count == catalog.capabilities.count,
                  catalog.capabilities.allSatisfy({ !$0.isEmpty })
            else { throw SessionValidationError(reason: "Workspace authority could not be verified.") }
            let authorityExpiry: Date?
            if let raw = catalog.authorityExpiresAt ?? binding.authorityExpiresAt {
                guard let parsed = Self.date(raw), Date() < parsed else {
                    throw SessionValidationError(reason: "Workspace authority has expired.")
                }
                authorityExpiry = parsed
            } else {
                authorityExpiry = nil
            }
            let retiredJobs = applyCatalogRemovals(catalog)
            let exposure: FeaturesPayload = try await api.send("GET", "/v1/features", authed: false)
            guard generation == requestGeneration else { return }
            guard exposure.organizationId == organization.id,
                  Self.date(exposure.evaluatedAt) != nil
            else { throw SessionValidationError(reason: "Workspace features could not be verified.") }
            self.authorityRevision = UUID()
            self.user = actor
            self.activeOrganization = organization
            self.capabilities = Set(catalog.capabilities)
            self.features = exposure.features
            self.serverFields = catalog.fieldIDs
            self.sessionDeadline = sessionExpiry
            self.authorityDeadline = authorityExpiry
            self.api.auth = .session
            self.api.displayName = actor.name ?? actor.email ?? ""
            self.api.openOrganization = (organization.id, organization.name)
            self.policyVersion = binding.policyVersion
            self.authorityGeneration = binding.generation
            self.authorityOrigin = api.normalizedOrigin
            self.error = nil
            self.startBusinessSetup = pendingSetupMatches(actor: actor.id, company: organization.id)
            self.phase = .ready
            if !retiredJobs, !can("job.view", feature: "jobs") { onJobAuthorityRevoked?() }
            saveSnapshot()
            onVerifiedIdentity?(actor.id, organization.id)
            scheduleExpiry(generation: requestGeneration,
                           deadline: min(sessionExpiry, authorityExpiry ?? sessionExpiry))
            verificationRevision = UUID()
        } catch {
            fail(error, generation: requestGeneration)
        }
    }

    private func scheduleExpiry(generation requestGeneration: UUID, deadline: Date) {
        // Capped at a year so a far-future expiry from the server can't overflow the conversion.
        let nanoseconds = UInt64(min(max(0, deadline.timeIntervalSinceNow), 31_536_000) * 1_000_000_000)
        expiryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled, let self, self.generation == requestGeneration else { return }
            self.invalidate(next: .failed)
            self.error = "Session or workspace authority expired. Sign in again."
        }
    }

    private func fail(_ failure: Error, generation requestGeneration: UUID) {
        guard generation == requestGeneration else { return }
        if failure.isTransientServerFailure, !defaults.bool(forKey: Self.explicitSignOutKey),
           adoptSnapshot(generation: requestGeneration) { return }
        let description = failure.plainMessage()
        // Only an answer that proves the session or membership is gone forgets the offline copy.
        // A captive portal or a CDN page must not end a technician's offline access.
        if failure is SessionValidationError || Self.accessDenied(failure) { forgetDeniedAccess() }
        invalidate(next: .failed)
        error = description
    }

    #if DEBUG
    /// Screenshot fixtures only (PaperPreview states screens): show a signed-out, expired or
    /// waiting screen without a server. Not reachable outside `--paper-preview`.
    func previewForce(_ next: Phase, error message: String? = nil, signingOut out: Bool = false) {
        guard PaperPreview.enabled else { return }
        // The picker keeps the account and its companies; every other state starts clean.
        if next == .choosingWorkspace { phase = next } else if next != .ready { invalidate(next: next) }
        error = message
        signingOut = out
    }
    #endif

    private static func date(_ value: String) -> Date? { JobFiltering.date(value) }
}
