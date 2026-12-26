import XCTest
@testable import Thorbis

/// A technician reads customers one by one, so the order and the missing cap decide whose job
/// says "Customer".
final class CustomerNameLookupTests: XCTestCase {
    private let now = ISO8601DateFormatter().date(from: "2026-12-25T15:00:00Z")!
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }
    private func job(_ customer: String?, _ status: String = "scheduled", at visit: String? = nil, updated: String? = nil) -> Job {
        Job(id: UUID().uuidString, customerId: customer, title: "T", status: status, createdAt: nil, updatedAt: updated,
            allowedTransitions: nil, scheduledFor: visit)
    }

    func testTodayThenUpcomingThenOpenThenFinished() {
        let order = CustomerNameLookup.order([
            job("a-old-done", "completed", at: "2025-01-02T15:00:00Z", updated: "2025-01-02T16:00:00Z"),
            job("b-new-done", "completed", at: "2026-12-24T15:00:00Z", updated: "2026-12-24T16:00:00Z"),
            job("c-unbooked", updated: "2026-12-20T00:00:00Z"),
            job("d-next-week", at: "2027-01-01T15:00:00Z"),
            job("e-tomorrow", at: "2026-12-26T15:00:00Z"),
            job("f-done-today", "completed", at: "2026-12-25T08:00:00Z", updated: "2026-12-25T09:00:00Z"),
            job("g-later-today", at: "2026-12-25T19:00:00Z"),
            job("h-canceled-today", "canceled", at: "2026-12-25T19:00:00Z", updated: "2026-12-25T09:00:00Z"),
            job(nil),
        ], now: now, calendar: calendar)
        XCTAssertEqual(order.open, ["f-done-today", "g-later-today", "e-tomorrow", "d-next-week", "c-unbooked"])
        XCTAssertEqual(order.finished, ["h-canceled-today", "b-new-done", "a-old-done"])
    }

    func testNobodyIsLeftOutAndTheNewestCustomerIsNotLast() {
        // The reported case: 46 customers, ids in the order they were made, the newest due tomorrow.
        var jobs = (0..<45).map { job(String(format: "customer-%03d", $0), "completed", updated: "2026-11-\(String(format: "%02d", $0 % 28 + 1))T00:00:00Z") }
        jobs.append(job("customer-999", at: "2026-12-26T15:00:00Z"))
        let order = CustomerNameLookup.order(jobs, now: now, calendar: calendar)
        XCTAssertEqual(order.open, ["customer-999"])
        XCTAssertEqual(Set(order.all).count, 46)
        XCTAssertEqual(order.all.count, 46, "Each customer once")
    }

    func testACustomerWithAnOpenAndAFinishedJobIsReadWithTheOpenOnes() {
        let order = CustomerNameLookup.order([job("a", "completed", updated: "2026-12-24T00:00:00Z"), job("a", at: "2027-02-01T00:00:00Z")], now: now, calendar: calendar)
        XCTAssertEqual(order, .init(open: ["a"], finished: []))
    }

    func testKnownNamesStayOnlyForTheJobsOnScreen() {
        func customer(_ id: String, _ name: String) -> Customer { Customer(id: id, name: name, archived: nil, createdAt: nil) }
        let kept = CustomerNameLookup.keepingKnown([customer("a", "New name")], jobs: [job("a"), job("b")],
                                                   known: [customer("a", "Old name"), customer("b", "Rivera"), customer("gone", "No job now")])
        XCTAssertEqual(kept.map(\.name), ["New name", "Rivera"])
    }
}

@MainActor
final class StoreCustomerNamesTests: XCTestCase {
    private func job(_ customer: String, _ status: String = "scheduled") -> Job {
        Job(id: "job-\(customer)", customerId: customer, title: "T", status: status, createdAt: nil, updatedAt: nil, allowedTransitions: nil)
    }
    private func customer(_ id: String) -> Customer { Customer(id: id, name: "Name \(id)", archived: nil, createdAt: nil) }

    func testEveryNameIsReadAfterTheJobsShowWithNoCap() async {
        let jobs = (0..<95).map { job("c\($0)", "completed") } + [job("open")]
        var asked: [[String]] = []
        let store = Store { [customer] _ in (jobs, [customer("open")]) }
        store.lookUpNames = { [customer] _, ids in
            asked.append(ids)
            return Dictionary(uniqueKeysWithValues: ids.map { ($0, customer($0)) })
        }
        let result = await store.refresh(APIClient())
        XCTAssertEqual(result, .applied)
        XCTAssertEqual(store.customerName("open"), "Name open", "The open job's name is there with the job")
        await store.waitForNames()
        XCTAssertEqual(asked.map(\.count), [30, 30, 30, 5])
        XCTAssertTrue(jobs.allSatisfy { store.customerName($0.customerId) == "Name \($0.customerId!)" })
    }

    func testACorrectedNameArrivesForEveryOpenJobNotOnlyTheFirstOnes() async {
        let jobs = (0..<45).map { job("c\($0)") } + [job("done", "completed")]
        // The refresh brings the first 30 names; the others were read after an earlier one.
        let first = (0..<30).map { customer("c\($0)") }
        var asked: [String] = []
        var name = "Old"
        let store = Store { _ in (jobs, first) }
        store.lookUpNames = { _, ids in
            asked += ids
            return Dictionary(uniqueKeysWithValues: ids.map { ($0, Customer(id: $0, name: name, archived: nil, createdAt: nil)) })
        }
        await store.refresh(APIClient())
        await store.waitForNames()
        XCTAssertEqual(store.customerName("c44"), "Old")
        name = "Corrected"
        asked = []
        await store.refresh(APIClient())
        XCTAssertEqual(store.customerName("c44"), "Old", "The earlier name stays until the new one is read")
        await store.waitForNames()
        XCTAssertEqual(store.customerName("c44"), "Corrected")
        XCTAssertEqual(asked.count, 15)
        XCTAssertEqual(store.customerName("done"), "Old", "A finished job only needs a name once")
        XCTAssertEqual(store.customers.count, 46, "Each customer once")
    }

    func testANameThatCouldNotBeReadThisTimeIsKept() async {
        var answer = [customer("a")]
        let store = Store { [job] _ in ([job("a", "scheduled")], answer) }
        await store.refresh(APIClient())
        answer = []
        await store.refresh(APIClient())
        XCTAssertEqual(store.customerName("a"), "Name a")
    }

    func testSigningOutStopsTheNamesStillBeingRead() async {
        var resume: CheckedContinuation<[String: Customer], Never>?
        let store = Store { [job] _ in ([job("a", "completed")], []) }
        store.lookUpNames = { _, _ in await withCheckedContinuation { resume = $0 } }
        await store.refresh(APIClient())
        while resume == nil { await Task.yield() }
        store.invalidate()
        resume?.resume(returning: ["a": customer("a")])
        for _ in 0..<20 { await Task.yield() }
        XCTAssertTrue(store.customers.isEmpty)
    }

    func testReadingNamesStopsWhenTheSignalGoesAndSkipsOnesThatCannotBeRead() async {
        let ids = (0..<13).map { "019f0000-0000-7000-8000-0000000000\(String(format: "%02d", $0))" }
        func record(_ id: String) -> URLProtocolFixture.Reply {
            .init(200, #"{"id":"\#(id)","organizationId":"o","name":"Name \#(id.suffix(2))","archived":false,"createdAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-01T00:00:00Z"}"#)
        }
        var routes = Dictionary(uniqueKeysWithValues: ids.map { ("/v1/customers/\($0)", record($0)) })
        routes["/v1/customers/\(ids[1])"] = .init(404, #"{"title":"not found","status":404}"#)
        routes["/v1/customers/\(ids[7])"] = URLProtocolFixture.offline
        let api = APIClient(session: URLProtocolFixture.session(routes: routes), baseURL: "https://app.thorbis.com")
        let found = await api.customerNames(ids)
        XCTAssertEqual(Set(found.keys), Set(ids[0..<12]).subtracting([ids[1], ids[7]]))
        XCTAssertFalse(URLProtocolFixture.recorded.contains { $0.url?.path == "/v1/customers/\(ids[12])" }, "The rest would get no answer either")
    }
}
