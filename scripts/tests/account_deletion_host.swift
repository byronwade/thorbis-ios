import Foundation

// Checks the rules for deleting an account on any machine with a Swift toolchain (Linux included).
// Built by test_account_deletion_host.py from Thorbis/Sources/AccountDeletion.swift and this file.
// ThorbisTests/AccountDeletionRulesTests.swift checks each rule on its own in the app's test run.

@main
struct AccountDeletionCheck {
    static func overview(_ available: Bool, _ status: String?, blocked: Bool = false, at: String = "1") -> AccountDeletionOverview {
        AccountDeletionOverview(
            available: available, kept: [],
            blockers: blocked ? [.init(kind: "network_data", message: "m", organizationId: nil, organizationName: nil)] : [],
            waitingVisits: 0, request: status.map { .init(status: $0, requestedAt: at) })
    }

    static func refusal(_ status: Int?, _ code: String? = nil) -> AccountDeletionRefusal {
        AccountDeletionRefusal(status: status, code: code, detail: "The server said so.", words: "Plain words.")
    }

    static func main() {
        var failures = 0
        func expect<Value: Equatable>(_ got: Value, _ wanted: Value, _ what: String) {
            guard got != wanted else { return }
            failures += 1
            print("\(what): got \(got), wanted \(wanted)")
        }

        // What the server's answer means, for every status, switched on and off.
        let standings: [(String?, on: AccountDeletionStanding, off: AccountDeletionStanding)] = [
            (nil, .offered(failedBefore: false), .askSupport(failedBefore: false)),
            ("requested", .underWay, .waiting), ("processing", .underWay, .waiting), ("completed", .underWay, .waiting),
            ("on_hold", .waiting, .waiting), ("canceled", .canceled, .canceled),
            ("failed", .offered(failedBefore: true), .askSupport(failedBefore: true)),
        ]
        for (status, on, off) in standings {
            let name = status ?? "no request"
            expect(AccountDeletionStanding(overview(true, status)), on, "\(name), on")
            expect(AccountDeletionStanding(overview(false, status)), off, "\(name), off")
            expect(AccountDeletionClock.asksAgain(.known(overview(true, status))), on == .underWay, "\(name), asks again")
            expect(AccountDeletionClock.asksAgain(.known(overview(false, status))), false, "\(name), off, asks again")
        }
        expect(AccountDeletionStanding(overview(true, "failed", blocked: true)), .blocked(failedBefore: true), "failed and blocked")

        // Every refusal of the request, with the overview silent and a first try.
        let ways: [(Int, String?, AccountDeletionProblem.Way)] = [
            (400, nil, .close), (409, "reauthentication_required", .password), (409, "reauthentication_rejected", .password),
            (409, "account_lifecycle_policy_unavailable", .support), (409, nil, .support), (429, nil, .password),
            (403, nil, .support), (404, nil, .support),
        ]
        for (status, code, way) in ways {
            let verdict = AccountDeletionVerdict.settle(refusal(status, code), before: nil, now: nil, askedBefore: false)
            guard case .refused(let problem) = verdict else { failures += 1; print("\(status) \(code ?? ""): \(verdict)"); continue }
            expect(problem.way, way, "\(status) \(code ?? "")")
        }
        for status in [nil, 408, 500, 503] as [Int?] {
            let name = status.map(String.init) ?? "nothing"
            expect(AccountDeletionVerdict.settle(refusal(status), before: nil, now: nil, askedBefore: false), .noAnswer, name)
            expect(AccountDeletionVerdict.settle(refusal(status), before: nil, now: overview(true, "requested"), askedBefore: false),
                   .taken, "\(name), then requested")
        }
        expect(AccountDeletionVerdict.settle(refusal(429), before: nil, now: nil, askedBefore: true), .noAnswer, "429 after a lost answer")

        let start = Date(timeIntervalSince1970: 1_000)
        expect(AccountDeletionClock.wait(since: start, now: start.addingTimeInterval(4)), 11, "wait")
        print("account deletion: \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
