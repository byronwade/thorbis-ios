import XCTest
@testable import Thorbis

/// The words on the wire for deleting an account. What the answers mean is in
/// `AccountDeletionRulesTests`; the way through the sheet is in `AccountDeletionModelTests`.
final class AccountDeletionTests: XCTestCase {
    func testServerReasonCodeIsRead() throws {
        let body = Data(#"{"type":"https://thorbis.com/problems/conflict","title":"conflict","status":409,"category":"conflict","detail":"the password could not be verified","code":"reauthentication_rejected"}"#.utf8)
        let problem = try JSONDecoder().decode(Problem.self, from: body)
        XCTAssertEqual(problem.code, "reauthentication_rejected")
        XCTAssertNil(Problem(title: "x", status: nil, detail: nil).code)
    }

    func testAnAnswerKeepsItsStatusCodeAndOwnWords() {
        let answered = AccountDeletionRefusal(Problem(title: "validation", status: 400, detail: "You are the only owner of Wade Plumbing.",
                                                      category: "validation"))
        XCTAssertEqual(answered.status, 400)
        XCTAssertEqual(answered.sentence, "You are the only owner of Wade Plumbing.")
        let lost = AccountDeletionRefusal(Problem(title: "Network error", status: nil, detail: "No signal", transportFailure: true))
        XCTAssertNil(lost.status)
        XCTAssertTrue(lost.leavesItOpen)
    }

    func testRequestBodyCarriesTheSelfServiceReason() throws {
        let data = try JSONEncoder().encode(AccountDeletionRequestBody(reauthenticationId: "proof"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String])
        XCTAssertEqual(json["reauthenticationId"], "proof")
        XCTAssertEqual(json["reason"], "self_service_account_deletion")
    }

    /// The email says which account it is about, and goes to the one address the app lists.
    func testTheSupportEmailNamesTheAccount() throws {
        let draft = try XCTUnwrap(AccountDeletionSupport.draft(email: "ramon@example.invalid"))
        XCTAssertEqual(draft.recipients, ["hello@thorbis.com"])
        XCTAssertEqual(draft.subject, "Delete my Thorbis account")
        XCTAssertEqual(draft.body, "Please delete my Thorbis account.\n\nThe email I sign in with: ramon@example.invalid")
        XCTAssertEqual(AccountDeletionSupport.draft(email: nil)?.body, "Please delete my Thorbis account.")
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
