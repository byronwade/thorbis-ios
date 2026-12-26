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
        XCTAssertNil(LeaveCompanyWords.unsent(UnsentWork()))
        XCTAssertEqual(LeaveCompanyWords.unsent(UnsentWork(changes: 1)), "1 change on this phone is not sent yet. Leaving deletes it.")
        XCTAssertEqual(LeaveCompanyWords.unsent(UnsentWork(checklists: 1)), "1 checklist on this phone is not sent yet. Leaving deletes it.")
        XCTAssertEqual(LeaveCompanyWords.unsent(UnsentWork(changes: 2, files: 1)),
                       "2 changes and 1 photo or document on this phone are not sent yet. Leaving deletes them.")
        XCTAssertEqual(LeaveCompanyWords.unsent(UnsentWork(changes: 1, files: 3, checklists: 2)),
                       "1 change, 3 photos or documents and 2 checklists on this phone are not sent yet. Leaving deletes them.")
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

    /// Checklists, team goals and company details wait in stores of their own. They are named before
    /// leaving and cleared after it, for this person and this company only.
    func testEveryKindOfUnsentWorkIsCountedAndCleared() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "unsent.\(UUID().uuidString)"))
        let origin = "https://app.thorbis.com", colleague = "019f0000-0000-7000-8000-000000000012"
        let box = FieldOutbox(directory: directory, defaults: defaults), media = PendingMediaStore(directory: directory)
        let draft = ChecklistDraft(runID: "run", templateID: "t", templateRevision: 1, template: .init(title: "HVAC service", items: []),
                                   started: true, unsent: ["suction": .init(done: true, text: "118")])
        func work(_ organizations: [String], of person: String) -> UnsentWork {
            .waiting(actorID: person, organizationIDs: organizations, origin: origin, outbox: box, media: media, defaults: defaults)
        }
        XCTAssertEqual(work([first, second], of: actor), UnsentWork())

        var phoneOnly: [String: Data] = [:]
        for (person, organization) in [(actor, first), (actor, second), (colleague, first)] {
            box.bind(actorID: person, organizationID: organization)
            box.enqueue(.note(.init(jobId: "job", body: "Waiting")), policyVersion: 1)
            media.bind(PendingMediaScope(actorID: person, organizationID: organization, origin: origin))
            try media.save(PendingMedia(id: UUID().uuidString, jobID: actor, filename: "leak.jpg", tags: [], capturedAt: Date(timeIntervalSince1970: 0),
                                        kind: "photo", mime: "image/jpeg"), data: Data([1]), context: try XCTUnwrap(media.captureContext))
            PendingTeamGoalEdits(defaults: defaults).put(.leaderboard(true), actorID: person, organizationID: organization)
            PendingOrganizationFacts(defaults: defaults).put(.init(key: "review_link", value: "https://a.example"), actorID: person, organizationID: organization)
            let owner = ChecklistDraftStore.owner(actorID: person, organizationID: organization)
            ChecklistDraftStore.save([draft], owner: owner, jobID: "job", defaults: defaults)
            phoneOnly["\(owner)|job"] = try JSONEncoder().encode(ChecklistRun(templateID: "t", done: ["filter"]))
            phoneOnly["\(owner)|opened-only"] = try JSONEncoder().encode(ChecklistRun(templateID: "t"))
        }
        defaults.set(phoneOnly, forKey: "thorbis.jobChecklists.v1")
        let one = UnsentWork(changes: 3, files: 1, checklists: 2)
        XCTAssertEqual(work([first], of: actor), one, "Not the open company")
        XCTAssertEqual(work([first, second], of: actor).total, one.total * 2, "Deleting an account ends every company")

        box.bind(actorID: actor, organizationID: first)
        media.bind(PendingMediaScope(actorID: actor, organizationID: first, origin: origin))
        XCTAssertEqual(work([first], of: actor), one, "The open company")
        box.clearWorkspace()
        media.clearWorkspace()
        UnsentWork.forget(actorID: actor, organizationID: first, defaults: defaults)
        XCTAssertEqual(work([first], of: actor), UnsentWork())
        XCTAssertEqual(work([second], of: actor), one)
        XCTAssertEqual(work([first], of: colleague), one)
    }
}
