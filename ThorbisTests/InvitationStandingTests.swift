import XCTest
@testable import Thorbis

/// Sending an invitation again, and what an invitation's link says before anyone joins.
@MainActor
final class InvitationStandingTests: XCTestCase {
    private func invitation(_ id: String, _ email: String = "ana@example.com", status: String = "pending",
                            expires: String = "2099-01-01T00:00:00.000Z", role: String = "technician", delivery: String? = nil) -> TeamInvitation {
        TeamInvitation(id: id, email: email, role: role, status: status, createdAt: "2026-12-20T00:00:00.000Z",
                       expiresAt: expires, delivery: delivery)
    }

    func testSetupCountsOnlyTheReplacementAndDoesNotPromiseAnUnconfirmedEmail() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let old = invitation("old", expires: "2026-01-01T12:00:00Z", delivery: "sent")
        let replacement = invitation("new", "ANA@example.com", delivery: "not_sent")
        let expired = invitation("other", "ben@example.com", status: "expired", delivery: "sent")
        let shown = TeamInvitationRules.shown([old, replacement, expired], now: now)
        XCTAssertEqual(shown.map(\.id), ["new", "other"])
        XCTAssertEqual(shown.map { TeamInvitationRules.setupStatus($0, now: now) }, ["Email not sent", "Invite expired"])
        XCTAssertEqual(TeamInvitationRules.setupStatus(old, now: now), "Invite expired")
        XCTAssertEqual(TeamInvitationRules.setupStatus(invitation("sent", delivery: "sent"), now: now), "Invite sent")
        XCTAssertEqual(TeamInvitationRules.setupStatus(invitation("none", delivery: "not_configured"), now: now), "Email not sent")
        XCTAssertEqual(TeamInvitationRules.setupStatus(invitation("pending"), now: now), "Invite pending")
    }

    func testAnAcceptedCanceledOrRejectedLinkNeverReopensInTeamOrSetup() {
        let closed = ["accepted", "canceled", "rejected"].map { invitation($0, status: $0) }
        let expired = invitation("expired", status: "expired")
        let failed = invitation("failed", "ben@example.com", delivery: "not_sent")
        XCTAssertEqual(TeamInvitationRules.shown(closed + [expired, failed]).map(\.id), ["expired", "failed"])
    }

    func testAnOldServerPendingLinkPastItsExpiryDoesNotFinishSetup() async throws {
        let expired = #"{"id":"old","email":"old@example.invalid","role":"technician","status":"pending","createdAt":"2000-01-01T00:00:00Z","expiresAt":"2000-01-08T00:00:00Z"}"#
        let current = #"{"id":"new","email":"new@example.invalid","role":"technician","status":"pending","createdAt":"2026-01-01T00:00:00Z","expiresAt":"2099-01-08T00:00:00Z"}"#
        let api = client([
            .init(200, #"{"items":[\#(expired)],"nextCursor":"next"}"#),
            .init(200, #"{"items":[\#(current)],"nextCursor":null}"#),
        ])
        let pending = try await api.pendingInvitations(requireComplete: true)
        XCTAssertEqual(pending.map(\.id), ["new"])
        XCTAssertEqual(URLProtocolFixture.recorded.count, 2)
    }

    func testOnlyTheSameLinkKeepsItsReceiptWhenTheServerOmitsDelivery() {
        let failed = invitation("same", delivery: "not_sent")
        let old = [failed, invitation("closed", delivery: "sent")]
        let fresh = [invitation("same"), invitation("replacement")]
        let list = TeamInvitationRules.refreshed(fresh, previous: old)
        XCTAssertEqual(list.map(\.id), ["same", "replacement"])
        XCTAssertEqual(list.map(\.delivery), ["not_sent", nil])
        let updated = [invitation("same", delivery: "sent"), invitation("same", "other@example.com"),
                       invitation("same", role: "admin"), invitation("same", delivery: "already_open")]
        XCTAssertEqual(TeamInvitationRules.refreshed(updated, previous: old).map(\.delivery),
                       ["sent", nil, nil, "not_sent"])
    }

    func testInviteRecoveryOnlyOffersAvailableActions() {
        let expired = invitation("old", status: "expired", delivery: "not_sent")
        let failed = invitation("live", delivery: "not_sent")
        let unconfigured = invitation("none", delivery: "not_configured")
        XCTAssertEqual(TeamInvitationRules.nextStep(expired, canResend: false, canShare: true),
                       "Ask an admin to invite this person again.")
        XCTAssertEqual(TeamInvitationRules.nextStep(expired, canResend: true, canShare: true),
                       "Choose Send again to give them a new link.")
        XCTAssertEqual(TeamInvitationRules.nextStep(failed, canResend: false, canShare: true),
                       "Share the link directly so they can join.")
        XCTAssertEqual(TeamInvitationRules.nextStep(failed, canResend: true, canShare: false),
                       "Choose Send again to retry the email.")
        XCTAssertEqual(TeamInvitationRules.nextStep(unconfigured, canResend: true, canShare: true),
                       "Email isn’t set up. Share the link directly.")
        XCTAssertNil(TeamInvitationRules.nextStep(invitation("pending"), canResend: true, canShare: true))
    }

    private func client(_ replies: [URLProtocolFixture.Reply], origin: String = "https://app.thorbis.com") -> APIClient {
        APIClient(session: URLProtocolFixture.session(replies), baseURL: origin)
    }

    private func reading(_ status: String, forThis: Bool? = nil, organization: String? = nil) -> InvitationLinkReading {
        InvitationLinkReading(status: status, organizationName: "Rossi Plumbing", emailHint: "a\u{2022}\u{2022}\u{2022}@example.com",
                              forThisEmail: forThis, organizationId: organization)
    }

    // MARK: Send again

    func testSendAgainAnswersTheNewInvitation() async throws {
        let api = client([.init(200, #"{"id":"new-1","email":"ana@example.com","role":"technician","status":"pending","createdAt":"2026-12-26T10:00:00.000Z","expiresAt":"2027-01-02T10:00:00.000Z","delivery":"sent"}"#)])
        let sent = try await api.resendInvitation("old-1")
        XCTAssertEqual(URLProtocolFixture.recorded.first?.url?.path, "/v1/organization/invitations/old-1/resend")
        XCTAssertEqual(URLProtocolFixture.recorded.first?.method, "POST")
        let list = TeamInvitationRules.replacing("old-1", with: sent, in: [invitation("a"), invitation("old-1"), invitation("b")])
        XCTAssertEqual(list.map(\.id), ["a", "new-1", "b"])
        // "Already open" hands back a row that may be in the list; it never shows twice.
        XCTAssertEqual(TeamInvitationRules.replacing("old-1", with: sent, in: [invitation("new-1"), invitation("old-1")]).map(\.id), ["new-1"])
    }

    func testEachDeliveryIsSaidPlainly() {
        XCTAssertEqual(TeamInvitationRules.resentWords(invitation("n", delivery: "sent")).text,
                       "New email sent to ana@example.com. The old link no longer works.")
        let duplicate = TeamInvitationRules.resentWords(invitation("n", delivery: "already_open"))
        XCTAssertEqual(duplicate.text, "This invitation already has a new link. No second email was sent.")
        XCTAssertNil(duplicate.wentOut, "Finding a recent link does not confirm the previous email arrived")
        XCTAssertNil(TeamInvitationRules.resentWords(invitation("unknown")).wentOut)
        XCTAssertTrue(TeamInvitationRules.createdWords(invitation("unknown")).contains("Email delivery was not confirmed"))
        for (delivery, wentOut) in [("sent", true), ("not_sent", false), ("not_configured", false)] {
            let words = TeamInvitationRules.resentWords(invitation("n", delivery: delivery))
            XCTAssertEqual(words.wentOut, wentOut, delivery)
            XCTAssertFalse(words.text.contains("_"), delivery)
        }
        XCTAssertTrue(TeamInvitationRules.resentWords(invitation("n", delivery: "not_configured")).text.contains("set up"))
        XCTAssertEqual(TeamInvitationRules.createdWords(invitation("n", delivery: "sent")), "Invite sent to ana@example.com.")
    }

    func testAnExpiredInvitationGivesWayToANewerOne() throws {
        let now = try XCTUnwrap(JobFiltering.date("2026-12-26T00:00:00.000Z"))
        let old = invitation("old", expires: "2026-12-01T00:00:00.000Z")
        XCTAssertTrue(old.isExpired(now: now))
        XCTAssertTrue(invitation("x", status: "expired").isExpired(now: now))
        XCTAssertEqual(TeamInvitationRules.shown([old, invitation("new", "Ana@Example.com")], now: now).map(\.id), ["new"])
        XCTAssertEqual(TeamInvitationRules.shown([old, invitation("other", "ben@example.com")], now: now).map(\.id), ["old", "other"])
    }

    func testAnAdminInviteNeedsPermissionManagers() {
        XCTAssertFalse(TeamInvitationRules.canResend(invitation("a", role: "admin"), managesPermissions: false))
        XCTAssertTrue(TeamInvitationRules.canResend(invitation("a", role: "admin"), managesPermissions: true))
        XCTAssertTrue(TeamInvitationRules.canResend(invitation("a"), managesPermissions: false))
    }

    func testSendAgainIsNotOfferedByAServerWithoutTheRoute() async {
        // The two origins keep the answers apart: each server is asked once.
        let missing = await client([.init(404, "404 Not Found", contentType: "text/plain")], origin: "http://localhost:4101").canResendInvitations()
        XCTAssertFalse(missing)
        let there = await client([.init(400, #"{"title":"validation","status":400,"detail":"validation failed: Invalid UUID"}"#)], origin: "http://localhost:4102").canResendInvitations()
        XCTAssertTrue(there)
        let unknown = await client([URLProtocolFixture.offline], origin: "http://localhost:4103").canResendInvitations()
        XCTAssertFalse(unknown)
    }

    // MARK: The link

    func testTheLinkIsReadWithoutAnAccount() async throws {
        let api = client([.init(200, #"{"status":"canceled","organizationName":"Rossi Plumbing","emailHint":"a•••@example.com","forThisEmail":null}"#)])
        let read = try await api.invitationLink(id: "invite-123")
        XCTAssertEqual(read?.status, "canceled")
        let request = try XCTUnwrap(URLProtocolFixture.recorded.first)
        XCTAssertEqual(request.url?.path, "/v1/public/invitation-links/read")
        XCTAssertEqual(try JSONSerialization.jsonObject(with: try XCTUnwrap(request.body)) as? [String: String], ["invitationId": "invite-123"])
    }

    func testAServerThatCannotReadLinksAnswersNothing() async throws {
        let plain = try await client([.init(404, "404 Not Found", contentType: "text/plain")]).invitationLink(id: "invite-123")
        XCTAssertNil(plain)
        let worded = try await client([.init(404, #"{"title":"not found","status":404,"detail":"route not found: POST /v1/public/invitation-links/read"}"#)]).invitationLink(id: "invite-123")
        XCTAssertNil(worded)
        // An invitation that never existed is a refusal with words, not a missing route.
        do {
            _ = try await client([.init(404, #"{"title":"not found","status":404,"detail":"invitation not found: invite-123"}"#)]).invitationLink(id: "invite-123")
            XCTFail("expected a refusal")
        } catch let problem as Problem { XCTAssertFalse(problem.isMissingRoute) }
    }

    func testEndingsComeInTheWebsOrder() {
        let company = "Rossi Plumbing"
        XCTAssertEqual(InvitationEnding.from(reading("canceled", forThis: false), signedIn: true), .canceled(company: company))
        XCTAssertEqual(InvitationEnding.from(reading("expired"), signedIn: false), .expired(company: company))
        XCTAssertEqual(InvitationEnding.from(reading("rejected", forThis: true), signedIn: true), .declined(company: company))
        XCTAssertEqual(InvitationEnding.from(reading("pending", forThis: false), signedIn: true),
                       .someoneElse(company: company, hint: "a\u{2022}\u{2022}\u{2022}@example.com"))
        XCTAssertEqual(InvitationEnding.from(reading("accepted", forThis: true, organization: "o-1"), signedIn: true),
                       .onTeam(company: company, organizationID: "o-1"))
        XCTAssertEqual(InvitationEnding.from(reading("accepted"), signedIn: false), .used(company: company))
        XCTAssertNil(InvitationEnding.from(reading("pending"), signedIn: false))
        XCTAssertNil(InvitationEnding.from(reading("pending", forThis: true), signedIn: true))
    }

    func testEndingsNameTheCompanyAndTheAccount() {
        XCTAssertEqual(InvitationEnding.canceled(company: "Rossi").message(), "It was taken back. If you still need to join, ask Rossi to send a new one.")
        XCTAssertEqual(InvitationEnding.expired(company: "Rossi").message(), "Ask Rossi for a new one.")
        XCTAssertEqual(InvitationEnding.someoneElse(company: "Rossi", hint: "a\u{2022}@example.com").message(account: "me@example.com"),
                       "It went to a\u{2022}@example.com from Rossi. You are signed in as me@example.com.")
    }

    // MARK: Too many tries

    func testTooManyTriesSaysAMinute() {
        let limited = Problem(title: nil, status: 429, detail: "Too many requests. Please try again later.")
        XCTAssertEqual(LoginCopy.message(for: limited.plainMessage()), "Too many tries. Wait a minute, then try again.")
        XCTAssertEqual(SignUpView.message(for: limited.plainMessage()), "Too many tries. Wait a minute, then try again.")
        XCTAssertEqual(PasswordChange.message(code: nil, status: 429, detail: nil), "Too many tries. Wait a minute, then try again.")
    }
}
