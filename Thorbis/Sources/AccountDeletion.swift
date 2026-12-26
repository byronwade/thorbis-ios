import SwiftUI

// How an account deletion stands (GET /v1/account-lifecycle/deletion): whether it can be done here,
// what stays, what stops it, and the person's own request. The server decides all of it, in the
// words shown. A server without the route keeps what the app did before: the request, and its
// state from deletion-requests/current (AccountData.swift).

struct AccountDeletionOverview: Decodable, Equatable {
    struct Kept: Decodable, Equatable, Identifiable {
        let id: String
        /// The policy's own words.
        let explanation: String

        /// A short name for the line.
        var title: String {
            switch id {
            case "company_business_records": "Company records stay"
            case "financial_and_tax_records": "Tax and money records stay"
            case "security_and_audit_logs": "Security logs stay"
            case "backups": "Backups clear over time"
            default: "Also kept"
            }
        }
    }

    struct Blocker: Decodable, Equatable {
        /// "only_owner", "visit_under_way" or "network_data".
        let kind: String
        let organizationId: String?
        let organizationName: String?
        let message: String

        var title: String {
            let company = organizationName ?? "Your company"
            return switch kind {
            case "only_owner": "\(company) needs another owner"
            case "visit_under_way": "A job is under way at \(company)"
            case "network_data": "You use Thorbis Network"
            default: "Not yet"
            }
        }

        /// The server's words, and where to go when it is about a company that isn't open.
        func explanation(openCompanyID: String?) -> String {
            guard kind == "only_owner", organizationId != openCompanyID, let organizationName else { return message }
            return "\(message) Open \(organizationName) to choose who that is."
        }
    }

    struct Request: Decodable, Equatable {
        let status: String
    }

    /// Offered here at all.
    let available: Bool
    let kept: [Kept]
    let blockers: [Blocker]
    /// Visits not started yet; they go back to the office.
    let waitingVisits: Int
    let request: Request?
}

/// What the danger zone shows. Pure, so every state is tested.
enum AccountDeletionStanding: Equatable {
    /// Being carried out now; it takes a minute or two.
    case underWay
    /// Asked for, but nobody is carrying it out. Nothing has been deleted.
    case waiting
    case canceled
    /// This server can't do it, so a person at Thorbis does.
    case askSupport
    case blocked
    /// `failedBefore`: an earlier request stopped and deleted nothing.
    case offered(failedBefore: Bool)

    init(_ overview: AccountDeletionOverview) {
        let status = overview.request?.status
        if AccountDeletionStanding.isUnderWay(status), overview.available { self = .underWay; return }
        switch status {
        case "canceled": self = .canceled
        case "on_hold", "requested", "processing", "completed": self = .waiting
        default:
            if !overview.available { self = .askSupport }
            else if !overview.blockers.isEmpty { self = .blocked }
            else { self = .offered(failedBefore: status == "failed") }
        }
    }

    static func isUnderWay(_ status: String?) -> Bool {
        ["requested", "processing", "completed"].contains(status ?? "")
    }
}

enum AccountDeletionWords {
    static let underWay = "Your account is being deleted"
    static let underWayDetail = "This usually takes a minute or two. You are signed out here when it is done. You can close this page."
    static let nothingYet = "Nothing has been deleted. Write to Thorbis support to go on."
    static let failedBefore = "Your account was not deleted. Something changed after you asked, so Thorbis stopped. Nothing was deleted. Try again below."
    static let mayBeDone = "You asked to delete your account, and you are signed out now. If you can still log in, it was not deleted. What you saved on this phone is still here."
    static let clearPhone = "Clear this phone"
    static let clearPhoneTitle = "Clear Thorbis on this phone?"
    static let clearPhoneDetail = "This removes what Thorbis saved on this phone, and every change that was not sent yet. If you still need those changes, log in first."
    static let noAnswer = "Thorbis didn\u{2019}t answer, so your account may already be on its way out. Check your connection, then try again."
    static let needsConnection = "Deleting your account needs a connection."

    /// What happens to work that is not done yet, said before anything is asked for.
    static func unfinished(waitingVisits: Int, unsent: Int) -> String {
        let visits = switch waitingVisits {
        case ...0: ""
        case 1: "The visit you have not started goes back to the office. "
        default: "The \(waitingVisits) visits you have not started go back to the office. "
        }
        let changes = switch unsent {
        case ...0: ""
        case 1: "1 change on this phone is not sent yet and will be lost. "
        default: "\(unsent) changes on this phone are not sent yet and will be lost. "
        }
        return "\(visits)\(changes)You are signed out on every device. This cannot be undone."
    }

    static func supportMail(email: String?) -> MailDraft? {
        MailDraft(recipients: [SupportReport.address], cc: [], bcc: [], subject: "Delete my Thorbis account",
                  body: "Please delete my Thorbis account.\n\nThe email I sign in with: \(email ?? "")")
    }
}

/// Remembers that a deletion was taken, so a sign-in that ends soon after is told together with it.
/// No answer of the server ever says "deleted": the sign-in just ends, as it does when a password is
/// changed or an owner takes someone off the team. So the app claims nothing and removes nothing by
/// itself; the login screen says what is known and offers to clear this phone (`mayBeDone`).
enum AccountDeletionWatch {
    private static let userKey = "thorbis.account-deletion.user"
    private static let sinceKey = "thorbis.account-deletion.since"
    private static let endedKey = "thorbis.account-deletion.sign-in-ended"
    /// Far longer than a deletion takes; after that a sign-in that ended has some other reason.
    static let lasts: TimeInterval = 86_400

    static func start(userID: String, at now: Date = Date(), defaults: UserDefaults = .standard) {
        defaults.set(userID, forKey: userKey)
        defaults.set(now.timeIntervalSince1970, forKey: sinceKey)
    }

    static func stop(defaults: UserDefaults = .standard) {
        for key in [userKey, sinceKey, endedKey] { defaults.removeObject(forKey: key) }
    }

    static func isOn(now: Date = Date(), defaults: UserDefaults = .standard) -> Bool {
        guard defaults.string(forKey: userKey) != nil else { return false }
        let age = now.timeIntervalSince1970 - defaults.double(forKey: sinceKey)
        return age >= 0 && age < lasts
    }

    /// The server ended the sign-in. True when that may be the deletion; it stays true until
    /// somebody signs in or this phone is cleared, also after the app was closed.
    static func signInEnded(now: Date = Date(), defaults: UserDefaults = .standard) -> Bool {
        if isOn(now: now, defaults: defaults) { defaults.set(true, forKey: endedKey) }
        return mayBeDone(defaults: defaults)
    }

    static func mayBeDone(defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: endedKey) }

    /// Somebody signed in here: the account is there after all, or it is another one, whose sign-in
    /// has nothing to do with the deletion.
    static func signedIn(userID: String, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: endedKey)
        if let watched = defaults.string(forKey: userKey), watched != userID { stop(defaults: defaults) }
    }

    /// The server said how the deletion stands: one that stopped is not waited for any more.
    static func heard(_ overview: AccountDeletionOverview, userID: String?, defaults: UserDefaults = .standard) {
        if let userID, AccountDeletionStanding(overview) == .underWay { start(userID: userID, defaults: defaults) }
        else { stop(defaults: defaults) }
    }

    /// Asked at each check of the session while a deletion is waited for, on whichever screen.
    @MainActor
    static func check(api: APIClient, userID: String?, defaults: UserDefaults = .standard) async {
        guard let userID, isOn(defaults: defaults), let overview = try? await api.accountDeletionOverview() else { return }
        heard(overview, userID: userID, defaults: defaults)
    }
}

extension APIClient {
    /// Nil from a server without the route.
    func accountDeletionOverview() async throws -> AccountDeletionOverview? {
        do {
            return try await send("GET", "/v1/account-lifecycle/deletion", requireFresh: true)
        } catch let problem as Problem where problem.isMissingRoute {
            return nil
        }
    }
}

/// The danger zone at the foot of Account and data.
struct AccountDeletionSection: View {
    let name: String
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var session: SessionController
    @State private var reading: Reading = .loading
    @State private var confirming = false
    @State private var handoff: DeviceHandoff?

    private enum Reading: Equatable {
        case loading
        /// A server that only takes the request.
        case older(AccountDeletionStatus.Request?)
        case known(AccountDeletionOverview)
        /// Nobody can ask for it here without a company open; support does it.
        case noCompany
        case failed(String)
    }

    private static let general = "Deleting your account removes your login and personal details. Job and invoice records belong to your company and stay with it."

    private var underWay: Bool {
        guard case .known(let overview) = reading else { return false }
        return AccountDeletionStanding(overview) == .underWay
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PaperSectionLabel(title: "Danger zone")
            switch reading {
            case .loading:
                words(Self.general)
                ThorbisLoadingLine(message: "Checking how this stands")
            case .older(let request?) where request.id.isEmpty == false:
                pending("You asked to delete this account. The request is being processed.")
            case .older:
                words(Self.general)
                deleteButton
            case .noCompany:
                words(Self.general)
                support("Ask us to delete it", "This opens an email to Thorbis support. Nothing is deleted until support has answered you.")
            case .failed(let message):
                words(Self.general)
                words(message)
                Button { Task { await read() } } label: {
                    Text("Try again").paperButton(.card, tone: .quiet, fills: true)
                }
                .buttonStyle(PressStyle())
                .accessibilityIdentifier("account-delete-reload")
            case .known(let overview):
                known(overview)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: session.verificationRevision) { await read() }
        .task(id: underWay) {
            // Read again until the account is gone; that answer signs this phone out.
            while underWay, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled else { return }
                await read()
            }
        }
        .deviceHandoffs($handoff)
        .sheet(isPresented: $confirming) {
            DeleteAccountSheet(name: name, company: session.activeOrganization?.name ?? "your company", overview: overview) { request in
                taken(request)
            }
        }
    }

    private var overview: AccountDeletionOverview? {
        if case .known(let overview) = reading { overview } else { nil }
    }

    @ViewBuilder private func known(_ overview: AccountDeletionOverview) -> some View {
        switch AccountDeletionStanding(overview) {
        case .underWay:
            pending("\(AccountDeletionWords.underWay). \(AccountDeletionWords.underWayDetail)")
        case .waiting:
            pending("Your request is waiting. \(AccountDeletionWords.nothingYet)")
            support("Email support", nil)
        case .canceled:
            pending("Your request was canceled. \(AccountDeletionWords.nothingYet)")
            support("Email support", nil)
        case .askSupport:
            words(Self.general)
            support("Ask us to delete it", "This opens an email to Thorbis support. Nothing is deleted until support has answered you.")
        case .blocked:
            words(Self.general)
            ForEach(Array(overview.blockers.enumerated()), id: \.offset) { _, blocker in
                blockerCard(blocker).padding(.bottom, 10)
            }
            support("Email support", "Can\u{2019}t change this yourself? Nothing is deleted until support has answered you.")
        case .offered(let failedBefore):
            if failedBefore { pending(AccountDeletionWords.failedBefore) }
            words(Self.general)
            deleteButton
        }
    }

    private func words(_ text: String) -> some View {
        Text(text)
            .font(Theme.font(14)).foregroundStyle(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4).padding(.bottom, 14)
    }

    private func pending(_ text: String) -> some View {
        Text(text)
            .font(Theme.font(14)).foregroundStyle(Theme.warning)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4).padding(.bottom, 14)
            .accessibilityIdentifier("account-deletion-pending")
    }

    private var deleteButton: some View {
        Button { confirming = true } label: {
            HStack(spacing: 8) {
                PaperIcon(.acctTrash, size: 15, color: Theme.destructive)
                Text("Delete my account")
            }
            .paperButton(.card, tone: .dangerQuiet, fills: true)
        }
        .buttonStyle(PressStyle())
        .accessibilityHint("Asks you to confirm before anything is deleted")
        .accessibilityIdentifier("account-delete")
    }

    private func support(_ title: String, _ detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let detail { words(detail) }
            Button { handoff = AccountDeletionWords.supportMail(email: session.user?.email).map(DeviceHandoff.mail) } label: {
                Text(title).paperButton(.card, tone: .quiet, fills: true)
            }
            .buttonStyle(PressStyle())
            .accessibilityHint("Starts an email to Thorbis support")
            .accessibilityIdentifier("account-delete-support")
        }
    }

    private func blockerCard(_ blocker: AccountDeletionOverview.Blocker) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(blocker.title).font(Theme.font(15, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
            Text(blocker.explanation(openCompanyID: session.activeOrganization?.id))
                .font(Theme.font(14)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            if blocker.kind == "only_owner", blocker.organizationId == session.activeOrganization?.id,
               session.can("organization.permissions.manage") {
                NavigationLink(value: PaperRoute.team) {
                    Text("Open Team").font(Theme.font(15, weight: .medium)).foregroundStyle(Theme.brandText)
                        .frame(minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
                .accessibilityHint("Choose the new owner there")
            }
        }
        .padding(.vertical, 14).padding(.horizontal, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    private func read() async {
        do {
            if let overview = try await api.accountDeletionOverview() {
                show(overview)
            } else {
                reading = .older(await api.currentAccountDeletion()?.request)
            }
        } catch is CancellationError {
        } catch {
            // What was read before stays; a lost signal does not undo it.
            guard reading == .loading || isFailure else { return }
            if session.activeOrganization == nil, let status = (error as? Problem)?.status, status == 403 || status == 409 {
                reading = .noCompany
            } else {
                reading = .failed(error.isConnectivityFailure ? AccountDeletionWords.needsConnection : error.plainMessage())
            }
        }
    }

    private var isFailure: Bool { if case .failed = reading { true } else { false } }

    private func show(_ overview: AccountDeletionOverview) {
        reading = .known(overview)
        AccountDeletionWatch.heard(overview, userID: session.user?.id)
    }

    /// The server took the request. A newer server is read again for how it stands.
    private func taken(_ request: AccountDeletionStatus.Request) {
        // An older server only takes the request, and nobody ends the sign-in for it minutes later.
        guard let known = overview else { reading = .older(request); return }
        if let id = session.user?.id { AccountDeletionWatch.start(userID: id) }
        reading = .known(AccountDeletionOverview(available: known.available, kept: known.kept, blockers: known.blockers,
                                                 waitingVisits: known.waitingVisits, request: .init(status: "requested")))
    }
}
