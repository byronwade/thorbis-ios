import XCTest
@testable import Thorbis

/// A change to the company's menu that didn't save says so, and Try again sends what is on screen.
@MainActor
final class CompanyMenuSaveTests: XCTestCase {
    private func layout(tabs: [String]) -> String {
        #"{"tabs":[\#((tabs + ["more"]).map { "\"\($0)\"" }.joined(separator: ","))],"hiddenTabs":[],"moreMenu":[{"id":"schedule","hidden":false}],"jobTabs":["overview"],"version":3}"#
    }
    private func defaults() -> UserDefaults {
        let name = "company-menu-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }
    private func opened(_ later: [URLProtocolFixture.Reply]) async -> (MenuLayout, APIClient) {
        let api = APIClient(session: URLProtocolFixture.session([.init(200, layout(tabs: ["schedule", "jobs"]))] + later),
                            baseURL: "https://app.thorbis.com")
        let menu = MenuLayout(defaults: defaults(), isPad: false, preview: false)
        await menu.refreshCompanyLayout(api: api)
        return (menu, api)
    }
    private func waitUntil(_ done: () -> Bool) async throws {
        for _ in 0..<300 where !done() { try await Task.sleep(nanoseconds: 10_000_000) }
    }
    private let refused = URLProtocolFixture.Reply(503, #"{"title":"internal","status":503,"detail":"connection pool exhausted"}"#)

    func testASaveThatFailsKeepsTheChangeAndSaysSo() async throws {
        let (menu, api) = await opened([refused])
        XCTAssertEqual(menu.source, .company)
        XCTAssertNil(menu.saveProblem)
        menu.tabs = [.jobs, .schedule]
        try await waitUntil { menu.saveProblem != nil }
        XCTAssertNotNil(menu.saveProblem)
        XCTAssertEqual(menu.tabs, [.jobs, .schedule], "What was changed stays on screen")
        withExtendedLifetime(api) {} // The menu holds it weakly, as in the app.
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET", "POST"])
    }

    func testTryAgainSendsWhatIsOnScreenAndClearsTheProblem() async throws {
        let (menu, api) = await opened([refused, .init(200, layout(tabs: ["jobs", "schedule"]))])
        menu.tabs = [.jobs, .schedule]
        try await waitUntil { menu.saveProblem != nil }
        await menu.retryCompanySave()
        XCTAssertNil(menu.saveProblem)
        XCTAssertEqual(menu.tabs, [.jobs, .schedule])
        withExtendedLifetime(api) {}
        XCTAssertEqual(URLProtocolFixture.recorded.map(\.method), ["GET", "POST", "POST"])
    }

    func testReadingTheSavedLayoutAgainClearsTheProblem() async throws {
        let (menu, api) = await opened([refused, .init(200, layout(tabs: ["schedule", "jobs"]))])
        menu.tabs = [.jobs, .schedule]
        try await waitUntil { menu.saveProblem != nil }
        await menu.refreshCompanyLayout(api: api)
        XCTAssertNil(menu.saveProblem, "The layout on screen is the saved one")
        XCTAssertEqual(menu.tabs, [.schedule, .jobs])
    }
}
