import XCTest
@testable import Thorbis

/// Ending your own place in the open company, and which company opens after it.
@MainActor
final class LeaveCompanyTests: XCTestCase {
    private let actor = "019f0000-0000-7000-8000-000000000011"
    private let first = "019f0000-0000-7000-8000-000000000001"
    private let second = "019f0000-0000-7000-8000-000000000002"

    private func signedIn(_ organization: String?) -> String {
        let active = organization.map { "\"\($0)\"" } ?? "null"
        return #"{"user":{"id":"\#(actor)","name":"Fixture technician","email":"fixture@example.invalid"},"session":{"userId":"\#(actor)","activeOrganizationId":\#(active),"expiresAt":"2099-10-27T12:00:00.000Z"}}"#
    }

    private func catalog(_ organization: String) -> String {
        #"{"authority":{"actorId":"\#(actor)","organizationId":"\#(organization)","policyVersion":1,"generation":"g"},"capabilities":["job.view"],"resources":[],"views":[]}"#
    }

    private func features(_ organization: String) -> String {
        #"{"organizationId":"\#(organization)","evaluatedAt":"2026-10-26T12:00:00.000Z","features":{}}"#
    }

    private func client(_ replies: [URLProtocolFixture.Reply]) -> APIClient {
        APIClient(session: URLProtocolFixture.session(replies), baseURL: "https://app.thorbis.com")
    }

    private func session(_ api: APIClient) -> SessionController {
        SessionController(api: api, defaults: UserDefaults(suiteName: "thorbis.leave.tests.\(UUID().uuidString)")!)
    }

    private var opened: [URLProtocolFixture.Reply] {
        [.init(200, signedIn(first)), .init(200, #"[{"id":"\#(first)","name":"Rossi Plumbing"},{"id":"\#(second)","name":"Bay Heating"}]"#),
         .init(200, catalog(first)), .init(200, features(first))]
    }

    func testAServerWithoutTheRouteOffersNothing() async throws {
        let none = try await client([.init(404, "404 Not Found", contentType: "text/plain")]).leaveOverview()
        XCTAssertNil(none)
    }

    func testTheServersReasonIsRead() async throws {
        let reason = "You own this company. Transfer ownership to someone else first, then you can leave."
        let read = try await client([.init(200, #"{"organizationId":"\#(first)","allowed":false,"reason":"\#(reason)","waiting":0,"underway":0}"#)]).leaveOverview()
        XCTAssertEqual(read?.allowed, false)
        XCTAssertEqual(read?.reason, reason)
    }

    func testLeavingOpensTheOtherCompany() async throws {
        let api = client(opened + [
            .init(200, #"{"organizationId":"\#(first)","leftAt":"2026-12-26T12:00:00.000Z","releasedVisits":2}"#),
            // The server let go of the company on this session, and one is left.
            .init(200, signedIn(nil)), .init(200, #"[{"id":"\#(second)","name":"Bay Heating"}]"#), .init(200, "{}"),
            .init(200, signedIn(second)), .init(200, catalog(second)), .init(200, features(second)),
        ])
        let session = session(api)
        await session.restore()
        var cleared: [String] = []
        session.onLeftCompany = { actorID, organizationID in cleared = [actorID, organizationID] }
        try await session.leaveCompany(first)
        XCTAssertEqual(cleared, [actor, first])
        XCTAssertEqual(session.phase, .ready)
        XCTAssertEqual(session.activeOrganization?.id, second)
        XCTAssertEqual(session.leftCompany, LeftCompanyNotice(company: "Rossi Plumbing", releasedVisits: 2))
        let post = try XCTUnwrap(URLProtocolFixture.recorded.first { $0.url?.path == "/v1/organization/leave" })
        XCTAssertEqual(post.method, "POST")
        XCTAssertTrue(String(decoding: post.body ?? Data(), as: UTF8.self).contains(first))
    }

    func testLeavingTheOnlyCompanyShowsTheScreenForPeopleWithNone() async throws {
        let api = client(opened + [
            .init(200, #"{"organizationId":"\#(first)","leftAt":"2026-12-26T12:00:00.000Z","releasedVisits":0}"#),
            .init(200, signedIn(nil)), .init(200, "[]"),
        ])
        let session = session(api)
        await session.restore()
        try await session.leaveCompany(first)
        XCTAssertEqual(session.phase, .noWorkspace)
        XCTAssertNotNil(session.user, "The account stays")
    }

    func testARefusalChangesNothing() async {
        let api = client(opened + [.init(409, #"{"title":"conflict","status":409,"detail":"You have a job under way. Finish it or ask the office to give it to someone else, then you can leave."}"#)])
        let session = session(api)
        await session.restore()
        var cleared = false
        session.onLeftCompany = { _, _ in cleared = true }
        do {
            try await session.leaveCompany(first)
            XCTFail("The server refused")
        } catch {
            XCTAssertTrue(LeaveCompanyWords.message(for: error).hasPrefix("You have a job under way."))
        }
        XCTAssertFalse(cleared)
        XCTAssertEqual(session.phase, .ready)
        XCTAssertNil(session.leftCompany)
        // A company opened on another screen in between is never the one left.
        do { try await session.leaveCompany(second); XCTFail("Not the open company") } catch {}
    }

    func testWords() {
        XCTAssertEqual(LeaveCompanyWords.consequences(waiting: 0),
                       "You lose access right away on every device. Your past work stays with the company. To come back, you need a new invitation.")
        XCTAssertTrue(LeaveCompanyWords.consequences(waiting: 1).contains("The visit you have not started goes back to the office."))
        XCTAssertTrue(LeaveCompanyWords.consequences(waiting: 3).contains("The 3 visits you have not started go back to the office."))
        XCTAssertNil(LeaveCompanyWords.unsent(changes: 0, files: 0))
        XCTAssertEqual(LeaveCompanyWords.unsent(changes: 1, files: 0), "1 change on this phone is not sent yet. Leaving deletes it.")
        XCTAssertEqual(LeaveCompanyWords.unsent(changes: 2, files: 1),
                       "2 changes and 1 photo or document on this phone are not sent yet. Leaving deletes them.")
        XCTAssertNil(LeaveCompanyWords.released(0))
        XCTAssertEqual(LeaveCompanyWords.released(1), "1 visit went back to the office.")
        XCTAssertEqual(LeaveCompanyWords.released(4), "4 visits went back to the office.")
        let lost = Problem(title: "Network error", status: nil, detail: "No connection.", transportFailure: true)
        XCTAssertTrue(LeaveCompanyWords.message(for: lost).contains("may still be in the company"), "Nobody knows yet")
    }

    func testOnlyAServerThatCanDoItIsRemembered() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "thorbis.leave.offer.\(UUID().uuidString)"))
        XCTAssertFalse(LeaveCompanyOffer.isKnown(origin: "https://a.example", defaults: defaults))
        LeaveCompanyOffer.remember(true, origin: "https://a.example", defaults: defaults)
        XCTAssertTrue(LeaveCompanyOffer.isKnown(origin: "https://a.example", defaults: defaults))
        XCTAssertFalse(LeaveCompanyOffer.isKnown(origin: "https://b.example", defaults: defaults))
        XCTAssertFalse(LeaveCompanyOffer.isKnown(origin: nil, defaults: defaults))
        LeaveCompanyOffer.remember(false, origin: "https://a.example", defaults: defaults)
        XCTAssertFalse(LeaveCompanyOffer.isKnown(origin: "https://a.example", defaults: defaults))
    }

    /// The queue of the company left goes; another company's waiting work stays.
    func testOnlyTheLeftCompanysQueueIsCleared() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let box = FieldOutbox(directory: directory, defaults: UserDefaults(suiteName: "outbox.\(UUID().uuidString)")!)
        box.bind(actorID: actor, organizationID: second)
        box.enqueue(.note(.init(jobId: "job", body: "Kept")), policyVersion: 1)
        box.bind(actorID: actor, organizationID: first)
        box.enqueue(.note(.init(jobId: "job", body: "Goes")), policyVersion: 1)
        box.clearWorkspace()
        XCTAssertTrue(box.entries.isEmpty)
        box.bind(actorID: actor, organizationID: first)
        XCTAssertTrue(box.entries.isEmpty)
        box.bind(actorID: actor, organizationID: second)
        XCTAssertEqual(box.entries.count, 1)
    }
}
