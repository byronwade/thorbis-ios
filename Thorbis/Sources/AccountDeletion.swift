import Foundation

// The rules for deleting an account: what the server's answers mean, the words for each, what to do
// next and when to ask again. No screen and no request in here, so every rule is tested on its own
// (`AccountDeletionRulesTests`, and `scripts/tests/account_deletion_host.swift` without a Mac).
// The server decides who can be deleted, what stays and what is in the way; this file only reads it.

/// GET /v1/account-lifecycle/deletion.
struct AccountDeletionOverview: Decodable, Equatable, Sendable {
    /// One line of what stays, in the policy's own words.
    struct Kept: Decodable, Equatable, Identifiable, Sendable {
        let id: String
        let explanation: String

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

    /// One thing that stops the deletion. The message is the server's and is shown word for word.
    struct Blocker: Decodable, Equatable, Sendable {
        static let onlyOwner = "only_owner"

        let kind: String
        let message: String
        let organizationId: String?
        let organizationName: String?

        var title: String {
            switch (kind, organizationName) {
            case (Self.onlyOwner, let company?): "\(company) needs another owner"
            case ("visit_under_way", let company?): "A job is under way at \(company)"
            case ("network_data", _): "You use Thorbis Network"
            default: "Something is in the way"
            }
        }

        /// The company whose Ownership page answers this, when it is the one that is open.
        func isAnsweredByOwnership(openCompanyID: String?) -> Bool {
            kind == Self.onlyOwner && organizationId != nil && organizationId == openCompanyID
        }

        /// Ownership is handed over inside the company, so another company has to be opened first.
        func openCompanyFirst(openCompanyID: String?) -> String? {
            guard kind == Self.onlyOwner, !isAnsweredByOwnership(openCompanyID: openCompanyID) else { return nil }
            guard let organizationName else { return "Open that company first to choose the new owner." }
            return "Open \(organizationName) first to choose the new owner."
        }
    }

    struct Request: Decodable, Equatable, Sendable {
        let status: String
        let requestedAt: String?

        /// Being carried out, or just done. The server starts a request within a minute or so.
        var isUnderWay: Bool { ["requested", "processing", "completed"].contains(status) }

        var askedAt: Date? {
            guard let requestedAt else { return nil }
            let format = ISO8601DateFormatter()
            format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = format.date(from: requestedAt) { return date }
            format.formatOptions = [.withInternetDateTime]
            return format.date(from: requestedAt)
        }
    }

    /// Whether the app may offer it at all. Off until Thorbis switches deletion on.
    let available: Bool
    let kept: [Kept]
    let blockers: [Blocker]
    /// Visits not started yet; they go back to the office.
    let waitingVisits: Int
    let request: Request?
    /// The last run stopped only for want of another owner, less than a day after it was asked for:
    /// once the company has one, the server starts it again without asking. Only the request itself
    /// says why it stopped, so this is filled in from `AccountDeletionStop`.
    var goesOnAfterTransfer = false

    private enum CodingKeys: String, CodingKey { case available, kept, blockers, waitingVisits, request }

    /// How long after asking a handover still starts the deletion again.
    static let transferCounts: TimeInterval = 86_400

    /// Worth asking the request why it stopped: nothing else can start it again.
    func mayGoOn(at now: Date) -> Bool {
        guard available, let request, request.status == "failed", let asked = request.askedAt else { return false }
        return now.timeIntervalSince(asked) <= Self.transferCounts
    }

    /// Whether a company still needs another owner.
    private var needsOwner: Bool { blockers.contains { $0.kind == Blocker.onlyOwner } }

    /// What this phone has to remember for the moment the sign-in ends; nil when nothing is coming.
    var watchStage: AccountDeletionWatch.Stage? {
        if goesOnAfterTransfer { return needsOwner ? .needsOwner : .handedOver }
        return AccountDeletionStanding(self) == .underWay ? .taken : nil
    }

    /// The same answer once the server has taken the request, for the time until it is read again.
    /// Asking twice returns the request that is already there, so its own status counts.
    func taken(status: String?) -> AccountDeletionOverview {
        AccountDeletionOverview(available: available, kept: kept, blockers: blockers, waitingVisits: waitingVisits,
                                request: Request(status: status ?? "requested", requestedAt: request?.requestedAt))
    }
}

/// GET /v1/account-lifecycle/deletion-requests/current, of which only why the last run stopped.
struct AccountDeletionStop: Decodable, Equatable, Sendable {
    struct Request: Decodable, Equatable, Sendable {
        let status: String
        let failureCode: String?
    }
    let request: Request

    var wantsAnOwner: Bool { request.status == "failed" && request.failureCode == "sole_owner_transfer_required" }
}

/// How the person's own deletion stands.
enum AccountDeletionStanding: Equatable, Sendable {
    /// Being carried out now. This phone is signed out when it is done.
    case underWay
    /// Asked for, but nobody is carrying it out: on hold, or deletion was switched off since.
    case waiting
    case canceled
    /// Not available in the app; a person at Thorbis does it. This is the usual answer today.
    case askSupport(failedBefore: Bool)
    case blocked(failedBefore: Bool)
    case offered(failedBefore: Bool)

    init(_ overview: AccountDeletionOverview) {
        let failed = overview.request?.status == "failed"
        if let request = overview.request, !failed {
            if request.status == "canceled" { self = .canceled }
            else if request.isUnderWay, overview.available { self = .underWay }
            // A status this version doesn't know waits too: it never offers to ask a second time.
            else { self = .waiting }
        } else if !overview.available {
            self = .askSupport(failedBefore: failed)
        } else if overview.goesOnAfterTransfer, overview.blockers.isEmpty {
            // The company was handed over: "try again" would be wrong a minute before it is deleted.
            self = .underWay
        } else {
            self = overview.blockers.isEmpty ? .offered(failedBefore: failed) : .blocked(failedBefore: failed)
        }
    }
}

/// An answer that was not a yes, in the few facts these rules need.
struct AccountDeletionRefusal: Equatable, Sendable {
    /// Nil when nothing answered.
    let status: Int?
    let code: String?
    /// The server's own sentence.
    let detail: String?
    /// The app's plain words for the same answer.
    let words: String
    /// There was no signal to send it with (`Problem.neverSent`).
    var neverSent = false

    /// The request may have been carried out all the same: nothing answered, or a server that broke
    /// or gave up on the way.
    var leavesItOpen: Bool {
        guard let status else { return !neverSent }
        return status == 408 || status >= 500
    }

    /// The server's sentence, but never its field-by-field text for developers.
    var sentence: String {
        guard let detail = detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty,
              !detail.lowercased().hasPrefix("validation failed") else { return words }
        return detail
    }
}

/// What the danger zone has to show.
enum AccountDeletionReading: Equatable, Sendable {
    case loading
    case didNotLoad(String)
    /// The server has no such page yet (404), or the person has no company open (403).
    case supportOnly
    case known(AccountDeletionOverview)

    var overview: AccountDeletionOverview? {
        if case .known(let overview) = self { overview } else { nil }
    }

    var standing: AccountDeletionStanding? { overview.map(AccountDeletionStanding.init) }

    /// After a read that failed. What was read before stays: a lost signal doesn't undo it.
    func after(_ refusal: AccountDeletionRefusal) -> AccountDeletionReading {
        // The sign-in is over, and with it everything this page could say.
        if refusal.status == 401 { return .didNotLoad(refusal.words) }
        if standing == .underWay { return self }
        switch refusal.status {
        case 403, 404: return .supportOnly
        case _ where overview != nil: return self
        case nil: return .didNotLoad(AccountDeletionWords.needsConnection)
        default: return .didNotLoad(refusal.words)
        }
    }
}

/// When the page asks the server again on its own.
enum AccountDeletionClock {
    static let interval: TimeInterval = 15

    /// Only while something is happening. A switched-off server or a waiting request never changes by itself.
    static func asksAgain(_ reading: AccountDeletionReading) -> Bool { reading.standing == .underWay }

    /// How long to wait since the last answer, so leaving the page and coming back asks no faster.
    static func wait(since last: Date?, now: Date) -> TimeInterval {
        guard let last else { return 0 }
        let passed = now.timeIntervalSince(last)
        // A clock that was set back waits one full turn, never longer.
        return passed < 0 ? interval : max(0, interval - passed)
    }
}

/// Where the person is in the sheet: the password, then the last question.
enum AccountDeletionStep: Equatable, Sendable { case password, lastQuestion }

/// Why a step did not go through, and the way on.
struct AccountDeletionProblem: Equatable, Sendable {
    enum Way: Equatable, Sendable {
        /// The password has to be typed again; an earlier check no longer counts.
        case password
        /// The same step again, with the same check.
        case tryAgain
        /// Something has to change first. The page behind the sheet says what.
        case close
        /// Not in the app; support does it.
        case support
    }
    let title: String
    let words: String
    let way: Way

    private static let notDeleted = "Your account was not deleted"

    static let noAnswer = AccountDeletionProblem(
        title: "No answer yet",
        words: "Thorbis did not answer, so your request may have arrived. Check your signal, then try again. Asking again is safe.",
        way: .tryAgain)

    private static func noConnection(_ way: Way) -> AccountDeletionProblem {
        .init(title: "No connection", words: AccountDeletionWords.needsConnection, way: way)
    }

    private static let notAvailable = AccountDeletionProblem(
        title: notDeleted,
        words: "Deleting an account isn\u{2019}t available in the app right now. Write to Thorbis support to go on.",
        way: .support)

    /// The password check. Nothing has been asked for yet, so an answer that got lost costs nothing.
    static func passwordCheck(_ refusal: AccountDeletionRefusal) -> AccountDeletionProblem {
        if refusal.status == nil { return noConnection(.password) }
        if refusal.leavesItOpen, refusal.status != 501 {
            return .init(title: "Your password was not checked", words: refusal.words, way: .password)
        }
        return answer(refusal)
    }

    /// Any answer from the server, for the password check and for the request itself.
    static func answer(_ refusal: AccountDeletionRefusal) -> AccountDeletionProblem {
        switch (refusal.status, refusal.code) {
        case (nil, _) where refusal.neverSent:
            noConnection(.tryAgain)
        case (409, "reauthentication_rejected"):
            .init(title: "That password isn\u{2019}t right", words: "Check it and try again. Nothing was deleted.", way: .password)
        case (409, "reauthentication_required"):
            .init(title: notDeleted, words: "Too much time passed. Enter your password again.", way: .password)
        case (429, _):
            .init(title: notDeleted, words: "Too many tries. Wait 15 minutes, then try again.", way: .password)
        case (400, _), (422, _):
            .init(title: notDeleted, words: refusal.sentence, way: .close)
        case (401, _):
            .init(title: "You are signed out", words: "Sign in again, then try again.", way: .close)
        case (403, _), (404, _), (409, _), (501, _):
            notAvailable
        default:
            .init(title: notDeleted, words: refusal.words, way: .tryAgain)
        }
    }
}

/// What a request that was not simply taken came to, once the server was read again.
enum AccountDeletionVerdict: Equatable, Sendable {
    /// The server has a request that the page did not know when the person asked: the one that got
    /// no answer arrived, however it went on from there.
    static func arrived(before: AccountDeletionOverview.Request?, now: AccountDeletionOverview?) -> Bool {
        guard let request = now?.request else { return false }
        return request.isUnderWay || request != before
    }

    /// The server has the request.
    case taken
    /// The server has something newer to say than this answer; the page shows it.
    case seePage
    case noAnswer
    case refused(AccountDeletionProblem)

    /// - Parameters:
    ///   - before: the request the page knew about when the person asked.
    ///   - now: the overview read after the answer; nil when that did not answer either.
    ///   - askedBefore: an earlier try got no answer, so it may have been taken.
    static func settle(_ refusal: AccountDeletionRefusal, before: AccountDeletionOverview.Request?,
                       now: AccountDeletionOverview?, askedBefore: Bool) -> AccountDeletionVerdict {
        if arrived(before: before, now: now) { return now?.request?.isUnderWay == true ? .taken : .seePage }
        if refusal.leavesItOpen { return .noAnswer }
        // The server says these only after it has looked for an earlier request and found none.
        let looked = refusal.status == 400 || refusal.status == 409
        if askedBefore, now == nil, !looked, refusal.status != 401 { return .noAnswer }
        return .refused(.answer(refusal))
    }
}

enum AccountDeletionWords {
    static let general = "Deleting your account removes your login and personal details. Job and invoice records belong to your company and stay with it."
    static let needsConnection = "Deleting an account needs a connection. Check your signal, then try again."
    static let underWay = "Your account is being deleted"
    static let underWayDetail = "This usually takes a minute or two. You are signed out here when it is done. You can close this page."
    static let waiting = "Your request is waiting"
    static let canceled = "Your request was canceled"
    static let nothingYet = "Nothing has been deleted. Write to Thorbis support to go on."
    static let failed = "Your account was not deleted"
    static let done = "Your account is deleted. You are signed out."
    /// The sign-in ended while a deletion could have been carried out, but it may also have run out.
    static let maybeDone = "You are signed out. You asked to delete your account, so it may be deleted by now."
    static let supportSubject = "Delete my Thorbis account"

    /// `address` is spelled out for a phone with no mail app.
    static func support(address: String) -> String {
        "This can\u{2019}t be done in the app right now, so Thorbis support does it for you. Write to \(address) from the email you sign in with. Nothing is deleted until support has answered you."
    }

    static func supportBody(email: String?) -> String {
        let account = email.map { "\n\nThe email I sign in with: \($0)" } ?? ""
        return "Please delete my Thorbis account.\(account)"
    }

    /// After a request that stopped. `offered` when it can be asked for again below.
    static func failedDetail(offered: Bool, blocked: Bool) -> String {
        if blocked { return "Nothing was deleted. See below what is in the way." }
        return offered ? "Nothing was deleted. You can try again below." : "Nothing was deleted."
    }

    /// The last question, one line for each thing that can't be taken back.
    static func lastQuestion(waitingVisits: Int, unsentChanges: Int, unsentFiles: Int) -> [String] {
        var lines: [String] = []
        if waitingVisits == 1 { lines.append("The visit you have not started goes back to the office.") }
        if waitingVisits > 1 { lines.append("The \(waitingVisits) visits you have not started go back to the office.") }
        if unsentChanges == 1 { lines.append("1 change on this phone is not sent yet and will be lost.") }
        if unsentChanges > 1 { lines.append("\(unsentChanges) changes on this phone are not sent yet and will be lost.") }
        if unsentFiles == 1 { lines.append("1 photo or file on this phone is not sent yet and will be lost.") }
        if unsentFiles > 1 { lines.append("\(unsentFiles) photos and files on this phone are not sent yet and will be lost.") }
        lines.append("What you keep only on this phone, like receipts and your saved signature, is deleted too.")
        lines.append("You are signed out on every device.")
        lines.append("This cannot be undone.")
        return lines
    }
}

/// Remembers on this phone that a deletion was asked for. The account can be gone before any screen
/// hears it, even while the app is closed; without this the person would read "Your session expired"
/// and their copies would stay behind.
///
/// A request the server took is not a deletion yet: a run can still stop with nothing deleted. So
/// what only this phone holds is erased when the server refuses the sign-in, never on the request.
struct AccountDeletionWatch: Codable, Equatable, Sendable {
    enum Stage: String, Codable, Sendable {
        /// Sent, but nothing answered: it may never have arrived.
        case sent
        /// The server has it and is carrying it out.
        case taken
        /// It stopped, and goes on by itself if a company gets another owner in time.
        case needsOwner
        /// The company has another owner, so the server starts it again.
        case handedOver
    }

    let userID: String
    /// Every company this phone knew for the person; some of their books are kept per company.
    let companyIDs: [String]
    /// When this was last heard; for a handover, when it was first heard.
    let since: Date
    let stage: Stage

    static let key = "thorbis.account-deletion.watch"
    static let setAsideKey = "thorbis.account-deletion.set-aside"
    /// The server gives up on a request it has not finished in an hour, so a sign-in that still works
    /// later than that was not deleted.
    static let settles: TimeInterval = 3_600
    /// A sign-in in use when the person asked stays good for at least six more days, so one that ends
    /// before five have passed ended with the account. Later than that nothing is claimed.
    static let tells: TimeInterval = 5 * 86_400
    /// How long the person's own books wait here once nobody can hear how it went. They asked for the
    /// deletion and were told that these go too, so they don't stay for good either.
    static let forgets: TimeInterval = 30 * 86_400

    /// The sign-in just ended: was that the deletion? Not while it waits for another owner, because
    /// then only a handover somewhere else could have started it.
    func explainsSignOut(at now: Date) -> Bool {
        stage != .needsOwner && (0..<Self.tells).contains(now.timeIntervalSince(since))
    }

    /// The sign-in was just confirmed, but the server did not say how the deletion stands: is there
    /// still something to wait for?
    func isOver(at now: Date) -> Bool {
        let limit = stage == .needsOwner ? AccountDeletionOverview.transferCounts + Self.settles : Self.settles
        return !(0..<limit).contains(now.timeIntervalSince(since))
    }

    /// The server starts a deletion again within minutes of the handover. When it has not for an hour,
    /// it won't, and the person has to be able to ask again.
    func isLate(at now: Date) -> Bool { stage == .handedOver && isOver(at: now) }

    static func load(_ defaults: UserDefaults) -> AccountDeletionWatch? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(AccountDeletionWatch.self, from: $0) }
    }

    func save(_ defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }

    static func clear(_ defaults: UserDefaults) { defaults.removeObject(forKey: key) }

    // MARK: People whose sign-in ended here before anybody heard how it went

    /// Keeps the person's own books for now, and remembers whose they are.
    func setAside(_ defaults: UserDefaults) {
        Self.saveSetAside(Self.everybodySetAside(defaults).filter { $0.userID != userID } + [self], defaults)
    }

    /// The person signed in here again, so the account is still there and their books are theirs.
    static func takeBack(_ userID: String, _ defaults: UserDefaults) -> AccountDeletionWatch? {
        let all = everybodySetAside(defaults)
        guard let back = all.first(where: { $0.userID == userID }) else { return nil }
        saveSetAside(all.filter { $0.userID != userID }, defaults)
        return back
    }

    /// Everybody whose deletion was being carried out and who has not come back in a month, once. One
    /// that still needed an owner when it was last heard was not deleted, so those books stay.
    static func takeForgotten(_ defaults: UserDefaults, at now: Date) -> [AccountDeletionWatch] {
        let all = everybodySetAside(defaults)
        let forgotten = all.filter { $0.isForgotten(at: now) }
        if !forgotten.isEmpty { saveSetAside(all.filter { !$0.isForgotten(at: now) }, defaults) }
        return forgotten.filter { $0.stage != .needsOwner }
    }

    func isForgotten(at now: Date) -> Bool { now.timeIntervalSince(since) >= Self.forgets }

    private static func everybodySetAside(_ defaults: UserDefaults) -> [AccountDeletionWatch] {
        defaults.data(forKey: setAsideKey).flatMap { try? JSONDecoder().decode([AccountDeletionWatch].self, from: $0) } ?? []
    }

    private static func saveSetAside(_ all: [AccountDeletionWatch], _ defaults: UserDefaults) {
        guard !all.isEmpty, let data = try? JSONEncoder().encode(all) else { return defaults.removeObject(forKey: setAsideKey) }
        defaults.set(data, forKey: setAsideKey)
    }
}
