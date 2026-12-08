import XCTest
@testable import Thorbis

final class NoSignalRuleTests: XCTestCase {
    func testOnlyAMissingAnswerIsNoSignal() {
        let notNoSignal: [Problem] = [
            // The title alone is not the rule: only the app's own transport catch sets the flag.
            Problem(title: "Network error", status: nil, detail: "x"),
            Problem(title: "Storage upload failed", status: nil, detail: nil),
            Problem(title: "Invalid record ID", status: nil, detail: nil),
            Problem(title: "Storage upload failed", status: 403, detail: nil),
            // A status means a server answered, whatever else is set.
            Problem(title: "Request Timeout", status: 408, detail: nil, transportFailure: true),
        ]
        for problem in notNoSignal {
            XCTAssertFalse(problem.isConnectivityFailure, "\(problem.title ?? "nil") \(problem.status.map(String.init) ?? "nil")")
        }
        XCTAssertTrue(Problem(title: "Network error", status: nil, detail: "x", transportFailure: true).isConnectivityFailure)
    }
}
