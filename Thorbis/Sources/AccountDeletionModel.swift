import Foundation

// Asking the server to delete the signed-in person's account, and reading how that stands. What
// each answer means is in AccountDeletion.swift; nothing here is ever queued for later.

/// The server's answer to a fresh password check: an id that pays for one deletion request.
struct AccountReauthentication: Decodable, Equatable {
    let reauthenticationId: String
}

struct AccountDeletionRequestBody: Encodable {
    let reauthenticationId: String
    let reason = "self_service_account_deletion"
}

/// POST /v1/account-lifecycle/deletion-requests. Only what the page needs: asking twice returns the
/// request that is already there, and that one can also be on hold.
struct AccountDeletionReceipt: Decodable, Equatable {
    let status: String?
}

extension APIClient {
    /// How the account stands. Always asked of the server: a kept answer could be a minute out of date.
    ///
    /// A run that stopped reads `failed`, also when a handover is about to start it again. Only the
    /// request says which of the two it is, so then that is read too. Without that answer there is no
    /// answer: "not deleted" could be wrong a minute later.
    func accountDeletionOverview() async throws -> AccountDeletionOverview {
        var overview = try await readAccountDeletion()
        guard overview.mayGoOn(at: Date()) else { return overview }
        do {
            let stop: AccountDeletionStop = try await send("GET", "/v1/account-lifecycle/deletion-requests/current", requireFresh: true)
            // Started again between the two reads, or it waited too long. The overview tells them apart.
            guard stop.request.status == "failed" else { return try await readAccountDeletion() }
            overview.goesOnAfterTransfer = stop.wantsAnOwner
        } catch let problem as Problem where problem.status == 404 {
            // No request after all, so nothing goes on.
        }
        return overview
    }

    private func readAccountDeletion() async throws -> AccountDeletionOverview {
        try await send("GET", "/v1/account-lifecycle/deletion", requireFresh: true)
    }

    /// Proves the person holding the phone knows the account's password. It is sent once and not kept.
    func reauthenticateAccount(password: String) async throws -> AccountReauthentication {
        struct Body: Encodable { let password: String }
        return try await send("POST", "/v1/account-lifecycle/reauthentications", body: Body(password: password))
    }

    func requestAccountDeletion(reauthenticationID: String) async throws -> AccountDeletionReceipt {
        try await send("POST", "/v1/account-lifecycle/deletion-requests",
                       body: AccountDeletionRequestBody(reauthenticationId: reauthenticationID))
    }
}

extension AccountDeletionRefusal {
    init(_ error: Error) {
        let problem = error as? Problem
        self.init(status: problem?.status, code: problem?.code, detail: problem?.detail, words: error.plainMessage(),
                  neverSent: problem?.neverSent ?? false)
    }
}

/// One person's way through deleting their account, for as long as the page is open.
@MainActor
final class AccountDeletionModel: ObservableObject {
    @Published private(set) var reading: AccountDeletionReading
    @Published private(set) var step: AccountDeletionStep
    @Published private(set) var problem: AccountDeletionProblem?
    @Published private(set) var busy = false
    /// A request got no answer, so it may have arrived.
    @Published private(set) var unanswered = false
    /// The password check that pays for one request. Kept after a lost answer: sending the same one
    /// again returns the same request. It never leaves memory.
    private(set) var proof: String?
    /// The request the page knew when the person asked; any other one is the one they asked for.
    private var before: AccountDeletionOverview.Request?
    private var lastRead: Date?
    /// The newest read; an older answer that comes in late is dropped.
    private var latestRead = UUID()
    private let now: () -> Date

    init(reading: AccountDeletionReading = .loading, step: AccountDeletionStep = .password,
         now: @escaping () -> Date = { Date() }) {
        self.reading = reading
        self.step = step
        self.now = now
    }

    /// True while the page should ask again on its own.
    var asksAgain: Bool { AccountDeletionClock.asksAgain(reading) }

    // MARK: Reading

    /// The page opened, or the app came back to it.
    func open(api: APIClient, session: SessionController) async {
        guard !asksAgain || AccountDeletionClock.wait(since: lastRead, now: now()) == 0 else { return }
        await read(api: api, session: session)
    }

    func tryAgain(api: APIClient, session: SessionController) async {
        reading = .loading
        await read(api: api, session: session)
    }

    /// Asks again until there is nothing left to wait for. When the account is gone the server
    /// refuses the read, and that ends the session (`SessionController`).
    func keepAsking(api: APIClient, session: SessionController,
                    sleep: @MainActor (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) async {
        while asksAgain, !Task.isCancelled {
            do { try await sleep(AccountDeletionClock.wait(since: lastRead, now: now())) } catch { return }
            guard asksAgain, !Task.isCancelled else { return }
            await read(api: api, session: session)
        }
    }

    func read(api: APIClient, session: SessionController) async {
        // Counted from the start of the read, so even one that fails at once is not repeated at once.
        lastRead = now()
        // A read sent next to the request may be answered before it and come in after it, and would
        // then undo what the request found. The request reads the server itself when it has to.
        guard !busy else { return }
        let read = UUID()
        latestRead = read
        do {
            let overview = try await api.accountDeletionOverview()
            guard latestRead == read else { return }
            show(overview, session: session)
        } catch is CancellationError {
        } catch {
            guard latestRead == read else { return }
            reading = reading.after(AccountDeletionRefusal(error))
        }
    }

    private func show(_ overview: AccountDeletionOverview, session: SessionController) {
        // The request that got no answer did arrive. From here the page tells how it goes.
        if unanswered, AccountDeletionVerdict.arrived(before: before, now: overview) { finish() }
        if !unanswered { session.hearAccountDeletion(overview) }
        var overview = overview
        if session.accountDeletionIsLate { overview.goesOnAfterTransfer = false }
        reading = .known(overview)
    }

    // MARK: Asking

    func checkPassword(_ password: String, api: APIClient) async {
        guard !busy else { return }
        busy = true
        problem = nil
        defer { busy = false }
        do {
            proof = try await api.reauthenticateAccount(password: password).reauthenticationId
            step = .lastQuestion
        } catch is CancellationError {
        } catch {
            problem = .passwordCheck(AccountDeletionRefusal(error))
        }
    }

    /// Sends the one request. True when the page behind the sheet has the story from here.
    func deleteAccount(api: APIClient, session: SessionController) async -> Bool {
        guard !busy else { return false }
        guard let proof else { step = .password; return false }
        busy = true
        problem = nil
        defer { busy = false }
        // A read still on its way was sent before this request and must not undo what it finds.
        latestRead = UUID()
        let askedBefore = unanswered
        if !askedBefore { before = reading.overview?.request }
        let refusal: AccountDeletionRefusal
        do {
            taken(status: try await api.requestAccountDeletion(reauthenticationID: proof).status, session: session)
            return true
        } catch {
            refusal = AccountDeletionRefusal(error)
        }
        // A yes this version can't read is still a yes.
        if let status = refusal.status, (200..<300).contains(status) {
            taken(status: nil, session: session)
            return true
        }
        // Remembered before the next request, which may already be refused because the account is gone.
        if refusal.leavesItOpen { session.watchAccountDeletion(.sent) }
        var overview: AccountDeletionOverview?
        if refusal.status != 401 {
            lastRead = now()
            overview = try? await api.accountDeletionOverview()
        }
        switch AccountDeletionVerdict.settle(refusal, before: before, now: overview, askedBefore: askedBefore) {
        case .taken, .seePage:
            finish()
            if let overview { show(overview, session: session) }
            return true
        case .noAnswer:
            unanswered = true
            problem = .noAnswer
            if let overview { reading = .known(overview) }
        case .refused(let refused):
            unanswered = false
            problem = refused
            if refused.way != .tryAgain { self.proof = nil }
            if refused.way == .password { step = .password }
            if let overview { show(overview, session: session) } else { session.stopWatchingAccountDeletion() }
        }
        return false
    }

    /// Leaving the sheet. A check no request has used is dropped; after a lost answer it is kept, so
    /// opening the sheet again goes on with the same request.
    func leave() {
        guard !unanswered else { return }
        finish()
    }

    private func taken(status: String?, session: SessionController) {
        finish()
        guard let overview = reading.overview else { return session.watchAccountDeletion(.taken) }
        lastRead = now()
        show(overview.taken(status: status), session: session)
    }

    private func finish() {
        proof = nil
        unanswered = false
        problem = nil
        step = .password
    }
}
