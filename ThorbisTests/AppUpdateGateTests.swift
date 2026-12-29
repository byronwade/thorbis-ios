import XCTest
@testable import Thorbis

/// MA-23: when the app asks for a newer build, and when it stays quiet.
@MainActor
final class AppUpdateGateTests: XCTestCase {
    private let quiet = AppUpdateScreen()
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar
    }
    private let morning = Date(timeIntervalSince1970: 1_798_214_400) // 2026-12-25 08:00 in Los Angeles

    private func defaults() -> UserDefaults {
        let name = "app-update-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }
    private func makeGate(_ store: UserDefaults? = nil, build: String = "120", debug: Bool = false) -> AppUpdateGate {
        AppUpdateGate(defaults: store ?? defaults(), build: build, debug: debug)
    }

    func testNoHeaderAsksNothing() {
        let gate = makeGate()
        XCTAssertFalse(gate.isNeeded)
        gate.askIfNeeded(on: quiet)
        XCTAssertFalse(gate.asking)
    }

    func testOnlyALowerBuildIsAskedToUpdate() {
        for (minimum, needed) in [("119", false), ("120", false), ("121", true)] {
            let gate = makeGate()
            gate.heard(minimum)
            XCTAssertEqual(gate.isNeeded, needed, minimum)
            gate.askIfNeeded(on: quiet)
            XCTAssertEqual(gate.asking, needed, minimum)
        }
    }

    func testAHeaderThatIsNotAWholeNumberIsIgnored() {
        let store = defaults()
        let gate = makeGate(store)
        for garbage in ["", " ", "abc", "12.5", "-200", "+200", "0", "200abc", "0x200", "٢٠٠", "99999999999999999999999"] {
            gate.heard(garbage)
            XCTAssertFalse(gate.isNeeded, garbage)
        }
        XCTAssertNil(store.object(forKey: AppUpdateGate.minimumKey))
        gate.heard(" 200 ")
        XCTAssertTrue(gate.isNeeded, "Spaces around a header's value are not part of it")
    }

    func testABuildThatSaysNothingAboutItsAgeIsNeverAsked() {
        for build in ["", "1.2", "local", "1"] {
            let gate = makeGate(build: build, debug: true)
            gate.heard("200")
            XCTAssertFalse(gate.isNeeded, build)
            gate.askIfNeeded(on: quiet)
            XCTAssertFalse(gate.asking, build)
        }
        let numbered = makeGate(build: "120", debug: true)
        numbered.heard("200")
        XCTAssertTrue(numbered.isNeeded, "A debug build with a real number is compared")
        let shipped = makeGate(build: "1", debug: false)
        shipped.heard("200")
        XCTAssertTrue(shipped.isNeeded, "Only a debug build's 1 is a placeholder")
    }

    func testAsksOnceADayHoweverItWasClosed() {
        let store = defaults()
        let gate = makeGate(store)
        gate.heard("121")
        gate.askIfNeeded(on: quiet, now: morning, calendar: calendar)
        XCTAssertTrue(gate.asking)
        gate.asking = false
        gate.wentToBackground()
        gate.askIfNeeded(on: quiet, now: morning.addingTimeInterval(15 * 3600), calendar: calendar)
        XCTAssertFalse(gate.asking, "11 that night is still the same day")

        let relaunched = makeGate(store)
        relaunched.askIfNeeded(on: quiet, now: morning.addingTimeInterval(3600), calendar: calendar)
        XCTAssertFalse(relaunched.asking, "A relaunch does not ask again the same day")
        relaunched.wentToBackground()
        relaunched.askIfNeeded(on: quiet, now: morning.addingTimeInterval(24 * 3600), calendar: calendar)
        XCTAssertTrue(relaunched.asking)
    }

    func testABusyScreenIsLeftAloneAndDoesNotUseUpTheDay() {
        let gate = makeGate()
        gate.heard("121")
        let busy = [AppUpdateScreen(signedIn: false), AppUpdateScreen(customerMode: true), AppUpdateScreen(sheetUp: true),
                    AppUpdateScreen(typing: true), AppUpdateScreen(openedForRecord: true)]
        for screen in busy {
            gate.askIfNeeded(on: screen, now: morning, calendar: calendar)
            XCTAssertFalse(gate.asking, "\(screen)")
            gate.wentToBackground()
        }
        XCTAssertTrue(gate.isNeeded, "Settings still says so")
        gate.askIfNeeded(on: quiet, now: morning, calendar: calendar)
        XCTAssertTrue(gate.asking)
    }

    func testAPauseThatNeverLeftTheAppAsksNothing() {
        let gate = makeGate()
        // Opened before any answer named a number, then Control Center was pulled down and closed.
        gate.askIfNeeded(on: quiet, now: morning, calendar: calendar)
        gate.heard("121")
        gate.askIfNeeded(on: quiet, now: morning, calendar: calendar)
        XCTAssertFalse(gate.asking, "The person is in the middle of something")

        gate.wentToBackground()
        gate.askIfNeeded(on: quiet, now: morning, calendar: calendar)
        XCTAssertTrue(gate.asking, "Coming back to the app is the time to ask")
    }

    func testTheHighestNumberIsRememberedWithNoSignal() {
        let store = defaults()
        let first = makeGate(store)
        first.heard("130")
        first.heard("121")
        XCTAssertEqual(store.integer(forKey: AppUpdateGate.minimumKey), 130)
        // Opened again with no answer from the server.
        XCTAssertTrue(makeGate(store).isNeeded)
        XCTAssertTrue(makeGate(store, build: "129").isNeeded)
        XCTAssertFalse(makeGate(store, build: "130").isNeeded, "The update settles it")
    }

    func testOnlyTheTestFlightAppIsOpened() {
        XCTAssertEqual(AppUpdateGate.testFlight.absoluteString, "itms-beta://")
        XCTAssertEqual(AppUpdateGate.byHand, "Open TestFlight and update Thorbis.")
    }

    // The one place answers are handled passes the header on, whatever the answer was.
    func testAnyV1AnswerCanNameTheMinimumBuild() async {
        func heard(_ path: String, _ reply: URLProtocolFixture.Reply) async -> [String] {
            let api = APIClient(session: URLProtocolFixture.session([reply]), baseURL: "https://app.thorbis.com")
            var values: [String] = []
            api.onMinimumBuild = { values.append($0) }
            do { let _: APIClient.EmptyResponse = try await api.send("GET", path, authed: false) } catch {}
            return values
        }
        let named = ["X-Thorbis-Minimum-Ios-Build": "121"]
        let answered = await heard("/v1/features", .init(200, "{}", headers: named))
        XCTAssertEqual(answered, ["121"])
        let refused = await heard("/v1/features", .init(422, "{}", headers: named))
        XCTAssertEqual(refused, ["121"])
        let silent = await heard("/v1/features", .init(200, "{}"))
        XCTAssertEqual(silent, [])
        let elsewhere = await heard("/api/auth/get-session", .init(200, "{}", headers: named))
        XCTAssertEqual(elsewhere, [], "Only the /v1 API speaks for the office")
    }
}
