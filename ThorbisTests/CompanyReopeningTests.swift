import XCTest
@testable import Thorbis

/// Every change names the company on screen. When the server has another one open for this sign-in,
/// the app opens its own again and sends the same change once more.
@MainActor
final class CompanyReopeningTests: XCTestCase {
    private let actor = "019f0000-0000-7000-8000-000000000011"
    private let org = "019f0000-0000-7000-8000-000000000001"
    private let job = "019f0000-0000-7000-8000-0000000000a1"

    private var signedIn: String {
        #"{"user":{"id":"\#(actor)","name":"Fixture technician","email":"fixture@example.invalid"},"session":{"userId":"\#(actor)","activeOrganizationId":"\#(org)","expiresAt":"2099-10-27T12:00:00.000Z"}}"#
    }
    private var catalog: String {
        #"{"authority":{"actorId":"\#(actor)","organizationId":"\#(org)","policyVersion":1,"generation":"g"},"capabilities":["job.view"],"resources":[],"views":[]}"#
    }
    private var features: String { #"{"organizationId":"\#(org)","evaluatedAt":"2026-10-26T12:00:00.000Z","features":{}}"# }
    private let refused = URLProtocolFixture.Reply(409, #"{"title":"conflict","status":409,"code":"organization_changed","detail":"You switched to another company in this browser. Reload this page to keep working. Nothing was saved."}"#)

    private func opened(_ replies: [URLProtocolFixture.Reply]) async -> (APIClient, SessionController) {
        let api = APIClient(session: URLProtocolFixture.session([
            .init(200, signedIn), .init(200, #"[{"id":"\#(org)","name":"Rossi Plumbing"}]"#), .init(200, catalog), .init(200, features),
        ] + replies), baseURL: "https://app.thorbis.com")
        let session = SessionController(api: api, defaults: UserDefaults(suiteName: "thorbis.reopen.tests.\(UUID().uuidString)")!)
        await session.restore()
        return (api, session)
    }

    private struct Body: Encodable { let name: String }

    func testAChangeNamesTheCompanyOnScreenAndAReadDoesNot() async throws {
        let (api, _) = await opened([.init(200, "{}"), .init(201, "{}"), .init(200, #"{"outcomes":[]}"#)])
        let _: APIClient.EmptyResponse = try await api.send("GET", "/v1/customers")
        let _: APIClient.EmptyResponse = try await api.send("POST", "/v1/customers", body: Body(name: "Ann"))
        let _: APIClient.EmptyResponse = try await api.send("POST", "/v1/commands", body: Body(name: "x"))
        let named = URLProtocolFixture.recorded.suffix(3).map { $0.header("Thorbis-Expected-Organization") }
        XCTAssertEqual(named, [nil, org, nil], "Queued work names its own company in each command")
    }

    func testTheCompanyIsOpenedAgainAndTheSameChangeIsSentOnceMore() async throws {
        let (api, session) = await opened([refused, .init(200, "{}"), .init(200, signedIn), .init(200, catalog), .init(200, features), .init(201, "{}")])
        let generation = session.generation
        let _: APIClient.EmptyResponse = try await api.send("POST", "/v1/customers", body: Body(name: "Ann"))
        let sent = URLProtocolFixture.recorded
        let changes = sent.filter { $0.url?.path == "/v1/customers" }
        XCTAssertEqual(changes.count, 2)
        XCTAssertEqual(changes[0].body, changes[1].body)
        let reopened = try XCTUnwrap(sent.first { $0.url?.path == "/api/auth/organization/set-active" })
        XCTAssertTrue(String(decoding: reopened.body ?? Data(), as: UTF8.self).contains(org))
        XCTAssertEqual(session.generation, generation, "The screens and what is typed on them stay")
        XCTAssertEqual(session.reopenedCompany?.company, "Rossi Plumbing")
    }

    func testWhenItCannotBeOpenedTheWordsNameTheCompany() async {
        let (api, session) = await opened([refused, .init(503, #"{"title":"Service unavailable","status":503}"#)])
        do {
            let _: APIClient.EmptyResponse = try await api.send("POST", "/v1/customers", body: Body(name: "Ann"))
            XCTFail("Nothing was saved")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Nothing was saved. This app is in \u{201C}Rossi Plumbing\u{201D}, but Thorbis had another company open. Try again in a minute.")
            XCTAssertFalse(error.isConnectivityFailure)
        }
        XCTAssertEqual(session.phase, .ready)
    }

    func testWithoutSignalTheChangeCanWaitOnThisPhone() async {
        let (api, session) = await opened([refused, URLProtocolFixture.offline])
        do {
            let _: APIClient.EmptyResponse = try await api.send("POST", "/v1/customers", body: Body(name: "Ann"))
            XCTFail("Nothing was saved")
        } catch {
            XCTAssertTrue(error.isConnectivityFailure)
            XCTAssertTrue(error.neverReachedServer)
        }
        // Read last, so the session lives until then: without one there is nothing to open again.
        XCTAssertEqual(session.phase, .ready)
    }

    /// The command route answers command by command. Work for this company is never set aside as refused.
    func testQueuedWorkStaysWhenTheServerHadAnotherCompanyOpen() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("outbox-reopen-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let box = FieldOutbox(directory: directory, defaults: UserDefaults(suiteName: "outbox.\(UUID().uuidString)")!)
        box.bind(actorID: actor, organizationID: org)
        let note = try XCTUnwrap(box.enqueue(.note(.init(jobId: job, body: "Gate code 4417")), policyVersion: 1))
        let outcome = #"{"outcomes":[{"commandId":"\#(note.id)","status":"rejected","category":"authorization","detail":"command was composed for a different organization"}]}"#
        let (api, session) = await opened([.init(200, outcome), .init(200, "{}"), .init(200, signedIn), .init(200, catalog), .init(200, features)])
        await box.drain(api: api, useCommandEndpoint: true)
        XCTAssertEqual(box.pending.map(\.id), [note.id])
        XCTAssertTrue(box.needsReview.isEmpty)
        XCTAssertNotNil(session.reopenedCompany)
    }
}
