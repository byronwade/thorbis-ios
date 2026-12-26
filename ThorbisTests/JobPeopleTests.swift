import XCTest
@testable import Thorbis

/// The names of people on jobs, for somebody without the right to read the team.
@MainActor
final class JobPeopleTests: XCTestCase {
    private func client(_ replies: [URLProtocolFixture.Reply]) -> APIClient {
        APIClient(session: URLProtocolFixture.session(replies), baseURL: "https://app.thorbis.com")
    }

    func testOneJobsPeopleComeHolderFirst() async throws {
        let api = client([.init(200, #"{"items":[{"userId":"a","displayName":"Jorge Alvarez"},{"userId":"me","displayName":"Ramon Marlowe"},{"userId":"b","displayName":"Dana Lee"}]}"#)])
        let people = try await api.peopleOnJob("019f0000-0000-7000-8000-000000000021")
        XCTAssertEqual(URLProtocolFixture.recorded.last?.url?.path, "/v1/jobs/019f0000-0000-7000-8000-000000000021/people")
        XCTAssertEqual(people.map(\.userId), ["a", "me", "b"])
        XCTAssertEqual(TeamNames.others(on: people, holder: "a", me: "me"), "Dana Lee", "The holder has a row of their own")
        XCTAssertNil(TeamNames.others(on: Array(people.prefix(2)), holder: "a", me: "me"))
    }

    func testEveryPageOfPeopleIsRead() async throws {
        let api = client([.init(200, #"{"items":[{"userId":"a","displayName":"Jorge Alvarez"}],"nextCursor":"a"}"#),
                          .init(200, #"{"items":[{"userId":"b","displayName":"Dana Lee"}]}"#)])
        let people = try await api.peopleOnJobs()
        XCTAssertEqual(people.map(\.displayName), ["Jorge Alvarez", "Dana Lee"])
        XCTAssertEqual(URLProtocolFixture.recorded.map { $0.url?.path }, ["/v1/jobs/people", "/v1/jobs/people"])
    }

    /// A technician may not read the roster, and on the new server still gets coworkers' names.
    func testATechnicianGetsNamesWithoutTheRoster() async {
        let refused = URLProtocolFixture.Reply(403, #"{"title":"Forbidden","status":403,"detail":"No."}"#)
        let names = await TeamNames.onJobs(client([refused, .init(200, #"{"items":[{"userId":"a","displayName":"Jorge Alvarez"}]}"#)]))
        XCTAssertEqual(names, ["a": "Jorge Alvarez"])
        let older = await TeamNames.onJobs(client([refused, .init(400, #"{"title":"Bad Request","status":400,"detail":"validation failed: id"}"#)]))
        XCTAssertNil(older, "An older server: what was known stays")
    }
}
