import XCTest
@testable import Thorbis

@MainActor
final class AccountRequestOnlyTests: XCTestCase {
    private let missingRequest = URLProtocolFixture.Reply(
        404, #"{"status":404,"title":"Not found","detail":"account lifecycle request not found: fixture"}"#
    )
    private let current = "/v1/account-lifecycle/deletion-requests/current"

    func testOnlyARecordNotFoundReplyConfirmsThereIsNoRequest() async {
        let api = APIClient(session: URLProtocolFixture.session([
            missingRequest,
            .init(404, "404 Not Found", contentType: "text/plain"),
            .init(503, #"{"status":503,"title":"Unavailable"}"#),
            URLProtocolFixture.offline,
            .init(200, #"{}"#),
            .init(200, #"{"request":{"id":""}}"#),
        ]), baseURL: "https://app.thorbis.com")
        let absent = await api.currentAccountDeletion()
        XCTAssertEqual(absent, AccountDeletionStatus(request: nil))
        for _ in 0..<5 {
            let unknown = await api.currentAccountDeletion()
            XCTAssertNil(unknown, "A missing route, an outage or an unreadable response cannot rule out an open request")
        }
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.url?.path), Array(repeating: current, count: 6))
    }

    func testLookingUpAConfirmedRequestNeverWritesOrAsksForAPassword() async throws {
        let api = APIClient(session: URLProtocolFixture.session([
            .init(200, #"{"request":{"id":"r1","status":"requested"}}"#),
        ]), baseURL: "https://app.thorbis.com")
        let received = await api.currentAccountDeletion()
        XCTAssertEqual(received?.request?.id, "r1")
        XCTAssertEqual(received?.request?.status, "requested")
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.url?.path), [current])
        let request = try XCTUnwrap(URLProtocolFixture.recorded.first)
        XCTAssertEqual(request.method, "GET")
        XCTAssertNil(request.body)
    }

    func testServerReasonCodeIsRead() throws {
        let body = Data(#"{"type":"https://thorbis.com/problems/conflict","title":"conflict","status":409,"category":"conflict","detail":"the password could not be verified","code":"reauthentication_rejected"}"#.utf8)
        let problem = try JSONDecoder().decode(Problem.self, from: body)
        XCTAssertEqual(problem.code, "reauthentication_rejected")
        XCTAssertNil(Problem(title: "x", status: nil, detail: nil).code)
    }

    func testTheRequestAnswerWithoutAStampIsRead() throws {
        let json = #"{"id":"r1","accountId":"a1","status":"requested","createdAt":"2026-12-26T12:00:00.000Z","updatedAt":"2026-12-26T12:00:00.000Z"}"#
        XCTAssertEqual(try JSONDecoder().decode(AccountDeletionStatus.Request.self, from: Data(json.utf8)).status, "requested")
    }

    func testAConfirmedRequestSurvivesALostSignalAndStillShowsItsLastStatus() {
        let request = AccountDeletionStatus.Request(id: "r1", status: "requested", requestedAt: nil)
        let confirmed = AccountRequestState.checking.updating(with: .init(request: request))
        XCTAssertEqual(confirmed, .confirmed(request, stale: false))
        let lost = confirmed.updating(with: nil)
        XCTAssertEqual(lost, .confirmed(request, stale: true))
        XCTAssertEqual(lost.updating(with: nil), lost)
        XCTAssertEqual(lost.updating(with: .init(request: request)), confirmed)
    }

    func testAConfirmedStatusCanChangeOrDisappearAfterANewRead() {
        let previous = AccountDeletionStatus.Request(id: "r1", status: "requested", requestedAt: nil)
        let now = AccountDeletionStatus.Request(id: "r1", status: "canceled", requestedAt: nil)
        let state = AccountRequestState.confirmed(previous, stale: true)
        XCTAssertEqual(state.updating(with: .init(request: now)), .confirmed(now, stale: false))
        XCTAssertEqual(state.updating(with: .init(request: nil)), .noRequest)
    }

    func testIncompleteReadsAndAnExplicitlyAbsentRequestStayDistinct() {
        XCTAssertEqual(AccountRequestState.checking.updating(with: nil), .unavailable)
        XCTAssertEqual(AccountRequestState.unavailable.updating(with: .init(request: nil)), .noRequest)
        XCTAssertEqual(AccountRequestState.noRequest.updating(with: nil), .unavailable)
    }

    func testTheSupportDraftUsesOnlyThorbisSupportAndOmitsPersonalDetails() throws {
        let draft = try XCTUnwrap(AccountRequestState.supportMail)
        XCTAssertEqual(draft.recipients, [SupportReport.address])
        XCTAssertEqual(draft.cc, [])
        XCTAssertEqual(draft.bcc, [])
        XCTAssertEqual(draft.subject, "Account deletion request")
        XCTAssertFalse(try XCTUnwrap(draft.body).contains("@"), "Do not prefill account or company details")
        XCTAssertFalse(try XCTUnwrap(draft.body).localizedCaseInsensitiveContains("password"))
    }

    func testEveryConfirmedStateDescribesTheRequestWithoutClaimingTheAccountWasRemoved() {
        let cases = ["requested": "received", "processing": "processing", "on_hold": "on hold",
                     "failed": "could not complete", "completed": "request complete", "canceled": "canceled"]
        for (status, words) in cases {
            let request = AccountDeletionStatus.Request(id: "r1", status: status, requestedAt: nil)
            XCTAssertTrue(request.message.contains(words), status)
            XCTAssertFalse(request.message.contains("account was deleted"))
        }
    }

    func testUnknownStatusesNeverClaimApprovalOrCompletion() {
        for status in [nil, "", "future"] {
            let request = AccountDeletionStatus.Request(id: "r1", status: status, requestedAt: nil)
            XCTAssertEqual(request.message, "Thorbis has a record of your account deletion request.")
        }
    }

    func testCurrentRequestAlwaysBypassesAnEarlierRead() async {
        let api = APIClient(session: URLProtocolFixture.session([
            .init(200, #"{"request":{"id":"r1","status":"requested"}}"#),
            .init(200, #"{"request":{"id":"r1","status":"on_hold"}}"#),
        ]), baseURL: "https://app.thorbis.com")
        let first = await api.currentAccountDeletion()
        let second = await api.currentAccountDeletion()
        XCTAssertEqual(first?.request?.status, "requested")
        XCTAssertEqual(second?.request?.status, "on_hold")
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.url?.path), [current, current])
    }

    func testNoSignalLeavesTheStatusUnknownAndNeverQueuesARequest() async {
        let api = APIClient(session: URLProtocolFixture.session([URLProtocolFixture.offline]),
                            baseURL: "https://app.thorbis.com")
        let unknown = await api.currentAccountDeletion()
        XCTAssertNil(unknown)
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET"])
    }

    func testAnEndedSignInNeverProvesDeletionOrDiscardsLocalWork() async {
        let api = APIClient(session: URLProtocolFixture.session([
            .init(200, #"{"request":{"id":"r1","status":"requested"}}"#), .init(200, "null")
        ]), baseURL: "https://app.thorbis.com")
        let session = SessionController(api: api, defaults: UserDefaults(suiteName: "thorbis.request.\(UUID().uuidString)")!)
        var discarded = false
        session.onSignedOut = { discarded = true }
        let status = await api.currentAccountDeletion()
        XCTAssertNotNil(status?.request)
        await session.restore()
        XCTAssertEqual(session.phase, .signedOut)
        XCTAssertNil(session.error)
        XCTAssertFalse(discarded)
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.url?.path), [current, "/api/auth/get-session"])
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
