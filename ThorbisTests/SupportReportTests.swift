import XCTest
@testable import Thorbis

final class SupportReportTests: XCTestCase {
    private let when = Date(timeIntervalSince1970: 1_798_000_000)

    func testTheReportNamesTheAppThePersonAndWhatIsWaiting() {
        let report = SupportReport(version: "1.4 (build 210)", device: "iPhone, iOS 18.6", userID: "user-1", companyID: "company-1",
                                   offline: true, waiting: 2, needsReview: 1, filesWaiting: 3)
        let lines = report.details.components(separatedBy: "\n")
        XCTAssertEqual(lines, ["Thorbis 1.4 (build 210)", "iPhone, iOS 18.6", "User: user-1", "Company: company-1",
                               "Signal: none right now", "Changes waiting to send: 2", "Changes that need a look: 1",
                               "Photos and files waiting to send: 3", "No recent problems on this phone."])
    }

    func testTheEmailsGoToTheOneAddressAndAskWhatHappened() throws {
        let report = SupportReport(version: "1.4 (build 210)", device: "iPhone, iOS 18.6", userID: "user-1")
        let ticket = try XCTUnwrap(report.supportDraft)
        XCTAssertEqual(ticket.recipients, ["hello@thorbis.com"])
        XCTAssertEqual(ticket.subject, "Thorbis support")
        let body = try XCTUnwrap(ticket.body)
        XCTAssertTrue(body.hasPrefix("What were you trying to do?"))
        XCTAssertTrue(body.hasSuffix(report.details))
        // Feedback says which app it is about, and nothing about the person or their work.
        let feedback = try XCTUnwrap(report.feedbackDraft)
        XCTAssertEqual(feedback.subject, "Thorbis feedback")
        XCTAssertFalse(try XCTUnwrap(feedback.body).contains("user-1"))
        XCTAssertNotNil(ticket.mailtoURL)
    }

    func testAFailureKeepsRecordIDsAndDropsLinkCodes() {
        let id = "00000000-0000-4000-8000-000000002214"
        XCTAssertEqual(RequestFailure.plainPath("/v1/jobs/\(id)/credit-notes"), "/v1/jobs/\(id)/credit-notes")
        XCTAssertEqual(RequestFailure.plainPath("/v1/invitations/aB3dE_9xYz"), "/v1/invitations/\u{2026}")
        let refused = RequestFailure(at: when, status: 403, method: "GET", path: "/v1/customers", title: "Not allowed")
        XCTAssertEqual(refused.line, "- \(when.ISO8601Format()) \u{00B7} 403 \u{00B7} GET /v1/customers \u{00B7} Not allowed")
        let silent = RequestFailure(at: when, status: nil, method: "POST", path: "/v1/customers", title: nil)
        XCTAssertTrue(silent.line.hasSuffix("no answer \u{00B7} POST /v1/customers"))
    }

    @MainActor
    func testTheClientRemembersTheLastFewFailuresNewestFirst() async {
        let refusals = (1...6).map { URLProtocolFixture.Reply(500, #"{"title":"Broke \#($0)","status":500}"#) }
        let api = APIClient(session: URLProtocolFixture.session(refusals), baseURL: "https://app.thorbis.com")
        for _ in refusals {
            do {
                let _: JobNoteRecord = try await api.send("GET", "/v1/customers", requireFresh: true)
                XCTFail("The server refused this read")
            } catch {}
        }
        XCTAssertEqual(api.recentFailures.map(\.title), ["Broke 6", "Broke 5", "Broke 4", "Broke 3", "Broke 2"])
        XCTAssertEqual(api.recentFailures.first?.status, 500)
        // Another person or company starts with a clean list.
        api.savedCopyScope = "someone-else"
        XCTAssertTrue(api.recentFailures.isEmpty)
    }
}
