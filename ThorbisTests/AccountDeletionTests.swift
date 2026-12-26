import XCTest
@testable import Thorbis

/// Paper v2 68 · Delete account — confirm.
final class AccountDeletionTests: XCTestCase {
    func testOnlyTheWordDeleteConfirms() {
        XCTAssertTrue(AccountDeletionOutcome.confirms("DELETE"))
        XCTAssertTrue(AccountDeletionOutcome.confirms(" delete "), "Case and stray spaces don't matter")
        XCTAssertFalse(AccountDeletionOutcome.confirms(""))
        XCTAssertFalse(AccountDeletionOutcome.confirms("DELET"))
        XCTAssertFalse(AccountDeletionOutcome.confirms("DELETE ME"))
    }

    func testServerReasonCodeIsRead() throws {
        let body = Data(#"{"type":"https://thorbis.com/problems/conflict","title":"conflict","status":409,"category":"conflict","detail":"the password could not be verified","code":"reauthentication_rejected"}"#.utf8)
        let problem = try JSONDecoder().decode(Problem.self, from: body)
        XCTAssertEqual(problem.code, "reauthentication_rejected")
        XCTAssertNil(Problem(title: "x", status: nil, detail: nil).code)
    }

    func testEveryRefusalSaysNothingWasDeleted() {
        XCTAssertEqual(AccountDeletionOutcome(signInCheck: 409, code: "reauthentication_rejected"), .wrongPassword)
        XCTAssertEqual(AccountDeletionOutcome(signInCheck: 409, code: "reauthentication_unavailable"), .notAvailable)
        XCTAssertNotEqual(AccountDeletionOutcome(signInCheck: 401), .wrongPassword, "A lapsed sign-in is not a wrong password")
        XCTAssertEqual(AccountDeletionOutcome(status: 409, detail: nil, code: "account_lifecycle_policy_unavailable"), .notAvailable)
        let again = AccountDeletionOutcome(status: 409, detail: "recent reauthentication is required", code: "reauthentication_required")
        XCTAssertEqual(again.message, "Thorbis needs to check your password again. Nothing was deleted. Try again.")
        XCTAssertTrue(AccountDeletionOutcome(signInCheck: 401).message?.contains("Nothing was deleted") == true)
        XCTAssertEqual(AccountDeletionOutcome(signInCheck: 429), .tooManyTries)
        XCTAssertEqual(AccountDeletionOutcome(signInCheck: 404), .notAvailable)
        XCTAssertEqual(AccountDeletionOutcome(status: 409, detail: "account lifecycle retention policy is not configured"), .notAvailable)
        for outcome in [AccountDeletionOutcome.wrongPassword, .tooManyTries, .notAvailable, AccountDeletionOutcome(signInCheck: 500)] {
            XCTAssertTrue(outcome.message?.contains("Nothing was deleted") == true, "\(outcome)")
        }
        XCTAssertEqual(AccountDeletionOutcome(status: 500, detail: nil).message, "Your account wasn't deleted. Try again.")
        XCTAssertNil(AccountDeletionOutcome.requested.message)
    }

    func testSignInCheckWithNoSignalSaysConnection() {
        let lost = Problem(title: "Network error", status: nil,
                           detail: "This needs a connection. Try again when you have signal.", transportFailure: true)
        XCTAssertEqual(AccountDeletionOutcome(signInCheckFailure: lost).message,
                       "Nothing was deleted. Check your connection and try again.")
        // The same failure read only by its status, as the sheet did, blames the password check.
        XCTAssertNotEqual(AccountDeletionOutcome(signInCheckFailure: lost),
                          AccountDeletionOutcome(signInCheck: lost.status, code: lost.code))
        // A missing status that is not a lost connection keeps the general words.
        XCTAssertEqual(AccountDeletionOutcome(signInCheckFailure: Problem(title: "Bad API URL", status: nil, detail: nil)).message,
                       "Thorbis couldn't check your password. Nothing was deleted. Try again.")
        // A server answer is still read by its status.
        XCTAssertEqual(AccountDeletionOutcome(signInCheckFailure: Problem(title: "conflict", status: 409, detail: nil,
                                                                          code: "reauthentication_rejected")), .wrongPassword)
        XCTAssertEqual(AccountDeletionOutcome(signInCheckFailure: Problem(title: nil, status: 429, detail: nil)), .tooManyTries)
    }

    func testRequestBodyCarriesTheSelfServiceReason() throws {
        let data = try JSONEncoder().encode(AccountDeletionRequestBody(reauthenticationId: "proof"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String])
        XCTAssertEqual(json["reauthenticationId"], "proof")
        XCTAssertEqual(json["reason"], "self_service_account_deletion")
    }
}

/// How a deletion stands (GET /v1/account-lifecycle/deletion), and the sign-in that ends with it.
@MainActor
final class AccountDeletionStandingTests: XCTestCase {
    private func overview(_ status: String? = nil, available: Bool = true, blockers: String = "[]", waiting: Int = 0) throws -> AccountDeletionOverview {
        let request = status.map { #","request":{"status":"\#($0)","requestedAt":"2026-12-26T12:00:00.000Z"}"# } ?? ""
        let json = #"{"available":\#(available),"kept":[{"id":"backups","explanation":"Backup copies age out."},{"id":"new_kind","explanation":"Something else."}],"blockers":\#(blockers),"waitingVisits":\#(waiting)\#(request)}"#
        return try JSONDecoder().decode(AccountDeletionOverview.self, from: Data(json.utf8))
    }

    private func standing(_ status: String?, available: Bool = true) throws -> AccountDeletionStanding {
        AccountDeletionStanding(try overview(status, available: available))
    }

    func testEveryStateOfARequest() throws {
        XCTAssertEqual(try standing(nil), .offered(failedBefore: false))
        XCTAssertEqual(try standing("failed"), .offered(failedBefore: true))
        for status in ["requested", "processing", "completed"] { XCTAssertEqual(try standing(status), .underWay, status) }
        XCTAssertEqual(try standing("on_hold"), .waiting)
        XCTAssertEqual(try standing("canceled"), .canceled)
        XCTAssertEqual(try standing(nil, available: false), .askSupport)
        // Taken once, but nobody carries requests out here any more.
        XCTAssertEqual(try standing("requested", available: false), .waiting)
        let owner = #"[{"kind":"only_owner","organizationId":"org-1","organizationName":"Rossi Plumbing","message":"You are the only owner of Rossi Plumbing. Make someone else the owner first, then delete your account."}]"#
        let blocked = try overview(blockers: owner)
        XCTAssertEqual(AccountDeletionStanding(blocked), .blocked)
        XCTAssertEqual(blocked.blockers.first?.title, "Rossi Plumbing needs another owner")
        XCTAssertEqual(blocked.blockers.first?.explanation(openCompanyID: "org-1"), blocked.blockers.first?.message)
        XCTAssertTrue(blocked.blockers.first?.explanation(openCompanyID: "org-2").hasSuffix("Open Rossi Plumbing to choose who that is.") == true)
        let network = try overview(blockers: #"[{"kind":"network_data","message":"Ask Thorbis support to do it."}]"#)
        XCTAssertEqual(network.blockers.first?.title, "You use Thorbis Network")
    }

    func testWhatStaysHasANameEvenWhenTheListGrows() throws {
        XCTAssertEqual(try overview().kept.map(\.title), ["Backups clear over time", "Also kept"])
    }

    func testWhatIsLostIsSaidFirst() {
        XCTAssertEqual(AccountDeletionWords.unfinished(waitingVisits: 0, unsent: 0), "You are signed out on every device. This cannot be undone.")
        XCTAssertEqual(AccountDeletionWords.unfinished(waitingVisits: 2, unsent: 1),
                       "The 2 visits you have not started go back to the office. 1 change on this phone is not sent yet and will be lost. You are signed out on every device. This cannot be undone.")
    }

    func testAnOlderServerKeepsTheOldFlow() async throws {
        let api = APIClient(session: URLProtocolFixture.session([
            .init(404, "404 Not Found", contentType: "text/plain"),
            .init(200, #"{"request":{"id":"r1","status":"requested"}}"#),
        ]), baseURL: "https://app.thorbis.com")
        let overview = try await api.accountDeletionOverview()
        XCTAssertNil(overview)
        let status = await api.currentAccountDeletion()
        XCTAssertEqual(status?.request?.id, "r1")
    }

    func testTheRequestAnswerWithoutAStampIsRead() throws {
        let json = #"{"id":"r1","accountId":"a1","status":"requested","createdAt":"2026-12-26T12:00:00.000Z","updatedAt":"2026-12-26T12:00:00.000Z"}"#
        XCTAssertEqual(try JSONDecoder().decode(AccountDeletionStatus.Request.self, from: Data(json.utf8)).status, "requested")
    }

    // MARK: The sign-in that ends

    private func defaults() -> UserDefaults { UserDefaults(suiteName: "thorbis.deletion.tests.\(UUID().uuidString)")! }

    func testTheWatchEndsOnItsOwnAndForSomebodyElse() {
        let store = defaults(), start = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertFalse(AccountDeletionWatch.isOn(now: start, defaults: store))
        AccountDeletionWatch.start(userID: "ana", at: start, defaults: store)
        XCTAssertTrue(AccountDeletionWatch.isOn(now: start.addingTimeInterval(120), defaults: store))
        XCTAssertFalse(AccountDeletionWatch.isOn(now: start.addingTimeInterval(2 * 86_400), defaults: store))
        AccountDeletionWatch.signedIn(userID: "ana", defaults: store)
        XCTAssertTrue(AccountDeletionWatch.isOn(now: start.addingTimeInterval(120), defaults: store))
        AccountDeletionWatch.signedIn(userID: "ben", defaults: store)
        XCTAssertFalse(AccountDeletionWatch.isOn(now: start.addingTimeInterval(120), defaults: store))
    }

    func testTheServersWordEndsTheWatch() throws {
        let store = defaults()
        AccountDeletionWatch.heard(try overview("processing"), userID: "ana", defaults: store)
        XCTAssertTrue(AccountDeletionWatch.isOn(defaults: store))
        for status in ["failed", "canceled", "on_hold", nil] {
            AccountDeletionWatch.start(userID: "ana", defaults: store)
            AccountDeletionWatch.heard(try overview(status), userID: "ana", defaults: store)
            XCTAssertFalse(AccountDeletionWatch.isOn(defaults: store), status ?? "no request")
        }
    }

    func testADeletionThatStoppedIsNoticedOnAnyScreen() async {
        let store = defaults()
        let api = APIClient(session: URLProtocolFixture.session([
            URLProtocolFixture.offline,
            .init(200, #"{"available":true,"kept":[],"blockers":[],"waitingVisits":0,"request":{"status":"failed","requestedAt":"2026-12-26T12:00:00.000Z"}}"#),
        ]), baseURL: "https://app.thorbis.com")
        await AccountDeletionWatch.check(api: api, userID: "ana", defaults: store)
        XCTAssertTrue(URLProtocolFixture.recorded.isEmpty, "Nobody asked for a deletion here")
        AccountDeletionWatch.start(userID: "ana", defaults: store)
        await AccountDeletionWatch.check(api: api, userID: "ana", defaults: store)
        XCTAssertTrue(AccountDeletionWatch.isOn(defaults: store), "No answer changes nothing")
        await AccountDeletionWatch.check(api: api, userID: "ana", defaults: store)
        XCTAssertFalse(AccountDeletionWatch.isOn(defaults: store))
    }

    private func signedOutSession(_ store: UserDefaults, _ replies: [URLProtocolFixture.Reply]) -> SessionController {
        SessionController(api: APIClient(session: URLProtocolFixture.session(replies), baseURL: "https://app.thorbis.com"), defaults: store)
    }

    /// A sign-in also ends when an owner takes someone off the team or a password is changed, so its
    /// end proves no deletion: nothing is claimed, and nothing on the phone is removed.
    func testASignInThatEndsClaimsNothingAndKeepsTheWork() async {
        let store = defaults()
        AccountDeletionWatch.start(userID: "ana", defaults: store)
        let session = signedOutSession(store, [.init(200, "null"), .init(200, "null")])
        var cleared = 0
        session.onSignedOut = { cleared += 1 }
        await session.restore()
        XCTAssertEqual(session.phase, .signedOut)
        XCTAssertNil(session.error)
        XCTAssertTrue(session.deletionMayBeDone)
        XCTAssertEqual(cleared, 0)
        // The app is closed and opened again, long after.
        let next = signedOutSession(store, [.init(200, "null")])
        await next.restore()
        XCTAssertTrue(next.deletionMayBeDone)

        next.onSignedOut = { cleared += 1 }
        next.clearAfterDeletion()
        XCTAssertEqual(cleared, 1)
        XCTAssertFalse(next.deletionMayBeDone)
        next.clearAfterDeletion()
        XCTAssertEqual(cleared, 1)
        await next.restore()
        XCTAssertFalse(next.deletionMayBeDone, "Said until the phone is cleared, then no more")
    }

    func testWithoutARequestAnEndedSignInIsOnlyThat() async {
        let session = signedOutSession(defaults(), [.init(200, "null")])
        var cleared = 0
        session.onSignedOut = { cleared += 1 }
        await session.restore()
        XCTAssertFalse(session.deletionMayBeDone)
        session.clearAfterDeletion()
        XCTAssertEqual(cleared, 0)
    }

    func testSigningInAgainProvesTheAccountIsThere() {
        let store = defaults()
        AccountDeletionWatch.start(userID: "ana", defaults: store)
        XCTAssertTrue(AccountDeletionWatch.signInEnded(defaults: store))
        AccountDeletionWatch.signedIn(userID: "ana", defaults: store)
        XCTAssertFalse(AccountDeletionWatch.mayBeDone(defaults: store))
        XCTAssertTrue(AccountDeletionWatch.isOn(defaults: store), "It may still be on its way")
    }

    func testTheWordsClaimNoDeletion() {
        XCTAssertTrue(AccountDeletionWords.mayBeDone.contains("If you can still log in, it was not deleted."))
        XCTAssertFalse(AccountDeletionWords.mayBeDone.contains("is deleted"))
    }
}

/// Texts and email stay out of the Inbox until the server can deliver them.
final class InboxMessagingGateTests: XCTestCase {
    func testWithoutMessagingTheInboxIsCallsAndNoticesOnly() {
        let access = CommsInboxAccess(workspace: false, notices: true, calls: true)
        XCTAssertEqual(access.sections, [.all, .calls, .voicemail, .notices])
        XCTAssertEqual(CommsInboxFilter.available(access), [.all, .unread, .calls])
        XCTAssertFalse(CommsInboxAccess(workspace: false, notices: false, calls: false).visible)
    }
}
