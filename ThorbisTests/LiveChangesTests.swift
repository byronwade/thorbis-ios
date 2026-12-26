import XCTest
@testable import Thorbis

/// The live line's rules, with no network: what a line says, what was heard before, how long to
/// wait, how a burst becomes one read, and when the line is open.
@MainActor
final class LiveChangesTests: XCTestCase {
    // MARK: What a line says

    func testReadsEachKindOfLine() {
        XCTAssertEqual(LiveEvent.parse(#"{"kind":"ready","at":"2026-12-26T03:00:00.000Z"}"#),
                       LiveEvent(kind: .ready, at: "2026-12-26T03:00:00.000Z"))
        XCTAssertEqual(LiveEvent.parse(#"{"kind":"beat","at":"a"}"#), LiveEvent(kind: .beat, at: "a"))
        XCTAssertEqual(LiveEvent.parse(#"{"kind":"refresh","at":"b"}"#), LiveEvent(kind: .refresh, at: "b"))
        XCTAssertEqual(LiveEvent.parse(#"{"kind":"end","at":"c"}"#), LiveEvent(kind: .end, at: "c"))
    }

    func testReadsChangesWithAndWithoutAnID() {
        let line = #"{"kind":"changes","at":"t","changes":[{"key":"k1","type":"job","id":"j1"},{"key":"k2","type":"price_book"}]}"#
        XCTAssertEqual(LiveEvent.parse(line)?.kind,
                       .changes([LiveChange(key: "k1", type: .job, id: "j1"), LiveChange(key: "k2", type: .priceBook)]))
    }

    func testIgnoresWhatItDoesNotKnow() {
        let line = #"{"kind":"changes","at":"t","changes":[{"key":"k1","type":"rocket"},{"type":"job"},{"key":"k2","type":"team"}]}"#
        XCTAssertEqual(LiveEvent.parse(line)?.kind, .changes([LiveChange(key: "k2", type: .team)]))
        XCTAssertEqual(LiveEvent.parse(#"{"kind":"hello","at":"t"}"#), LiveEvent(kind: .other, at: "t"))
        XCTAssertNil(LiveEvent.parse(""))
        XCTAssertNil(LiveEvent.parse("<html>"))
    }

    func testAScreenHearsOnlyWhatItShows() {
        let news = LiveNews.changes([LiveChange(key: "k", type: .job, id: "J1"), LiveChange(key: "k", type: .customer)])
        XCTAssertTrue(news.concerns(.any(.job)))
        XCTAssertTrue(news.concerns(.one(.job, "j1")))
        XCTAssertFalse(news.concerns(.one(.job, "j2")))
        XCTAssertTrue(news.concerns(.one(.job, nil)))
        XCTAssertTrue(news.concerns(.one(.customer, "c9")), "a change with no id may be any customer")
        XCTAssertFalse(news.concerns(.any(.invoice)))
        XCTAssertTrue(LiveNews.everything.concerns(.one(.invoice, "i1")))
    }

    // MARK: The rules

    func testAnEntryCountsOnceAndTheOldestIsForgotten() {
        var seen = LiveSeenKeys()
        XCTAssertTrue(seen.isNew(LiveChange(key: "k", type: .estimate, id: "e1")))
        XCTAssertFalse(seen.isNew(LiveChange(key: "k", type: .estimate, id: "e1")))
        XCTAssertTrue(seen.isNew(LiveChange(key: "k", type: .customer)), "one change may arrive as two entries")
        for index in 0..<(LiveSeenKeys.limit - 2) { XCTAssertTrue(seen.isNew(LiveChange(key: "n\(index)", type: .job))) }
        XCTAssertFalse(seen.isNew(LiveChange(key: "k", type: .estimate)))
        XCTAssertTrue(seen.isNew(LiveChange(key: "one more", type: .job)))
        XCTAssertTrue(seen.isNew(LiveChange(key: "k", type: .estimate)), "the oldest entry made room")
    }

    func testTheWaitDoublesUpToThirtySeconds() {
        var backoff = LiveBackoff()
        XCTAssertEqual((0..<7).map { _ in backoff.next(random: 0) }, [1, 2, 4, 8, 16, 30, 30])
        XCTAssertEqual(backoff.next(random: 1), 36, accuracy: 0.001)
        backoff.reset()
        XCTAssertEqual(backoff.next(retryAfter: 12, random: 0), 12)
        XCTAssertEqual(backoff.next(retryAfter: 1, random: 0), 2)
    }

    func testABurstIsOneReadAndOneMoreForWhatCameDuringIt() {
        var burst = LiveBurst()
        XCTAssertTrue(burst.arrived())
        XCTAssertFalse(burst.arrived())
        burst.waited()
        XCTAssertFalse(burst.arrived())
        XCTAssertFalse(burst.arrived())
        XCTAssertTrue(burst.finished(), "something came while the screen was read")
        burst.waited()
        XCTAssertFalse(burst.finished())
        XCTAssertTrue(burst.arrived())
    }

    // MARK: A screen

    func testAScreenReadsOnceForABurstAndQuietly() async {
        let screen = LiveRefresher()
        var reads: [Bool] = []
        screen.follow([.any(.job)]) { reads.append(LiveRefresh.quiet && SavedCopies.liveOnly) }
        screen.visible = true
        for index in 0..<5 { screen.hear(.changes([LiveChange(key: "\(index)", type: .job)])) }
        screen.hear(.changes([LiveChange(key: "x", type: .invoice)]))
        await until("one read") { !reads.isEmpty }
        try? await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(reads, [true])
    }

    func testAHiddenOrHeldScreenCatchesUpWithOneRead() async {
        let screen = LiveRefresher()
        var reads = 0
        screen.follow([.any(.job)]) { reads += 1 }
        for index in 0..<3 { screen.hear(.changes([LiveChange(key: "\(index)", type: .job)])) }
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(reads, 0, "nothing is read off screen")
        screen.held = true
        screen.visible = true
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(reads, 0, "nothing is read under an open sheet")
        screen.held = false
        await until("one read") { reads > 0 }
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(reads, 1)
    }

    func testAReadIsStoppedWhenASheetOpensAndRunsAgainAfterIt() async {
        let screen = LiveRefresher()
        var started = 0, finished = 0
        screen.follow([.any(.job)]) {
            started += 1
            try? await Task.sleep(for: .milliseconds(started == 1 ? 60_000 : 1))
            if !Task.isCancelled { finished += 1 }
        }
        screen.visible = true
        screen.hear(.everything)
        await until("the read started") { started == 1 }
        screen.held = true
        screen.held = false
        await until("it ran again") { finished == 1 }
        XCTAssertEqual(started, 2)
    }

    // MARK: Paged lists

    private struct LiveRow: Identifiable {
        let id: Int
    }

    func testAPagedRefreshStopsBeforeFollowingACursorTwice() async {
        var requested: [String?] = []
        do {
            _ = try await LiveRefresh.pages(covering: 3) { cursor in
                requested.append(cursor)
                // A finite trail keeps the test bounded even when the reader misses the loop.
                let next = [1: "a", 2: "b", 3: "a"][requested.count]
                return ([LiveRow(id: 1)], next)
            }
            XCTFail("A cursor loop cannot replace what is on screen with a partial list.")
        } catch {
            XCTAssertEqual((error as? Problem)?.title, "Paging stopped")
        }
        XCTAssertEqual(requested, [nil, "a", "b"])
    }

    func testAPagedRefreshRejectsAnEmptyContinuationEvenAtTheEndOfTheScreen() async {
        do {
            _ = try await LiveRefresh.pages(covering: 1) { _ in ([LiveRow(id: 1)], "") }
            XCTFail("A blank cursor cannot continue a list.")
        } catch {
            XCTAssertEqual((error as? Problem)?.title, "Paging stopped")
        }
    }

    func testAPagedRefreshCoversTheScreenAcrossOverlappingPages() async throws {
        let (rows, next) = try await LiveRefresh.pages(covering: 3) { cursor in
            if cursor == nil { return ([LiveRow(id: 1), LiveRow(id: 2)], "second") }
            XCTAssertEqual(cursor, "second")
            return ([LiveRow(id: 2), LiveRow(id: 3)], "third")
        }
        XCTAssertEqual(rows.map(\.id), [1, 2, 3])
        XCTAssertEqual(next, "third")
    }

    // MARK: The line

    func testTheLineReopensAtOnceWithTheLastTimeItHeard() async {
        let (live, server) = line()
        var news: [LiveNews] = []
        var ready = 0
        live.onNews = { news.append($0) }
        live.onReady = { ready += 1 }
        live.follow(LivePlace(signIn: UUID(), checked: UUID()))
        await until("open") { server.asked.count == 1 }
        server.say(#"{"kind":"ready","at":"t1"}"#)
        server.say(#"{"kind":"changes","at":"t2","changes":[{"key":"k","type":"job","id":"j"}]}"#)
        server.say(#"{"kind":"end","at":"t3"}"#)
        await until("open again") { server.asked.count == 2 }
        // The server repeats what it said in the last half minute.
        server.say(#"{"kind":"changes","at":"t4","changes":[{"key":"k","type":"job","id":"j"},{"key":"k2","type":"job"}]}"#)
        await until("second news") { news.count == 2 }
        XCTAssertEqual(server.asked, [nil, "t3"])
        XCTAssertEqual(ready, 1)
        XCTAssertEqual(news, [.changes([LiveChange(key: "k", type: .job, id: "j")]), .changes([LiveChange(key: "k2", type: .job)])])
        XCTAssertEqual(server.waits, [], "a planned end is not a failure")
        live.follow(nil)
    }

    func testAnAccessChangeAndItsReplayRefreshEachTypeOnce() async {
        // An access change ends an open stream without naming other records in that batch.
        // On reconnect the server checks access first and may replay more of the same entry.
        let (live, server) = line()
        defer { live.follow(nil) }
        var news: [LiveNews] = []
        live.onNews = { news.append($0) }
        live.follow(LivePlace(signIn: UUID(), checked: UUID()))
        await until("open") { server.asked.count == 1 }
        server.say(#"{"kind":"ready","at":"2026-12-26T11:59:58.000Z"}"#)
        server.say(#"{"kind":"changes","at":"2026-12-26T12:00:00.000Z","changes":[{"key":"k","type":"team"},{"key":"k","type":"access"}]}"#)
        server.say(#"{"kind":"end","at":"2026-12-26T12:00:00.000Z"}"#)
        await until("reopen after membership changed") { server.asked.count == 2 }
        XCTAssertEqual(server.asked, [nil, "2026-12-26T12:00:00.000Z"])
        server.say(#"{"kind":"ready","at":"2026-12-26T12:00:00.000Z"}"#)
        server.say(#"{"kind":"changes","at":"2026-12-26T12:00:01.000Z","changes":[{"key":"k","type":"team"},{"key":"k","type":"access"},{"key":"k","type":"job","id":"j"}]}"#)
        await until("replayed job") { news.count == 2 }
        XCTAssertEqual(news, [
            .changes([LiveChange(key: "k", type: .team), LiveChange(key: "k", type: .access)]),
            .changes([LiveChange(key: "k", type: .job, id: "j")])
        ])
    }

    func testTheLineClosesOffScreenAndOpensWhereItLeftOff() async {
        let (live, server) = line()
        let person = UUID()
        live.follow(LivePlace(signIn: person, checked: UUID()))
        await until("open") { server.asked.count == 1 }
        server.say(#"{"kind":"beat","at":"t1"}"#)
        try? await Task.sleep(for: .milliseconds(50))
        live.follow(nil)
        await until("closed") { server.closed == 1 }
        live.follow(LivePlace(signIn: person, checked: UUID()))
        await until("open again") { server.asked.count == 2 }
        live.follow(LivePlace(signIn: person, checked: UUID()))
        XCTAssertEqual(server.asked, [nil, "t1"], "a new check of the same sign-in keeps the open line")
        live.follow(LivePlace(signIn: UUID(), checked: UUID()))
        await until("another company") { server.asked.count == 3 }
        XCTAssertEqual(server.asked.last, .some(nil), "nothing is carried to another sign-in")
        live.follow(nil)
    }

    func testAFailureWaitsLongerEachTime() async {
        let (live, server) = line()
        server.refusals = [URLError(.networkConnectionLost), LiveRefusal(status: 503), LiveRefusal(status: 429, retryAfter: 20)]
        live.follow(LivePlace(signIn: UUID(), checked: UUID()))
        await until("open at the fourth try") { server.asked.count == 4 }
        XCTAssertEqual(server.waits.count, 3)
        XCTAssertTrue(zip(server.waits, [1.0, 2.0, 20.0]).allSatisfy { $0 >= $1 && $0 <= $1 * 1.2 }, "\(server.waits)")
        live.follow(nil)
    }

    func testARefusalKeepsTheLineClosed() async {
        let (live, server) = line()
        let person = UUID()
        server.refusals = [LiveRefusal(status: 401), LiveRefusal(status: 404)]
        let checked = UUID()
        live.follow(LivePlace(signIn: person, checked: checked))
        await until("asked") { server.asked.count == 1 }
        try? await Task.sleep(for: .milliseconds(50))
        live.follow(nil)
        live.follow(LivePlace(signIn: person, checked: checked))
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(server.asked.count, 1, "still signed out as far as the server is concerned")
        live.follow(LivePlace(signIn: person, checked: UUID()))
        await until("asked after the sign-in was checked") { server.asked.count == 2 }
        try? await Task.sleep(for: .milliseconds(50))
        live.follow(LivePlace(signIn: person, checked: UUID()))
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(server.asked.count, 2, "a server without the line is not asked again")
        live.follow(LivePlace(signIn: UUID(), checked: UUID()))
        await until("asked after a new sign-in") { server.asked.count == 3 }
        live.follow(nil)
    }

    func testASilentLineIsDroppedAndOpenedAgain() async {
        let (live, server) = line()
        live.follow(LivePlace(signIn: UUID(), checked: UUID()))
        await until("open") { server.asked.count == 1 }
        server.say(#"{"kind":"ready","at":"t1"}"#)
        try? await Task.sleep(for: .milliseconds(50))
        server.endSilence()
        await until("open again") { server.asked.count == 2 }
        XCTAssertEqual(server.asked, [nil, "t1"])
        XCTAssertEqual(server.closed, 1)
        live.follow(nil)
    }

    // MARK: The request

    func testTheRequestAsksForLinesAndGivesThemInOrder() async throws {
        let body = "{\"kind\":\"ready\",\"at\":\"t1\"}\n{\"kind\":\"end\",\"at\":\"t2\"}\n"
        let api = APIClient(session: URLProtocolFixture.session([.init(200, body, contentType: "application/x-ndjson; charset=utf-8")]),
                            baseURL: "https://app.thorbis.com")
        var heard: [String] = []
        for try await text in try await api.liveChanges(since: "2026-12-26T03:00:00.000Z") { heard.append(text) }
        XCTAssertEqual(heard.compactMap { LiveEvent.parse($0)?.kind }, [.ready, .end])
        let request = try XCTUnwrap(URLProtocolFixture.recorded.first)
        XCTAssertEqual(request.url?.path, "/v1/live/changes")
        XCTAssertEqual(URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems,
                       [URLQueryItem(name: "since", value: "2026-12-26T03:00:00.000Z")])
        XCTAssertEqual(request.method, "GET")
        XCTAssertEqual(request.header("Accept"), "application/x-ndjson")
    }

    func testARefusedRequestSaysWhyAndLeavesTheSignInAlone() async {
        let api = APIClient(session: URLProtocolFixture.session([.init(503, "{}", headers: ["Retry-After": "7"]), .init(401)]),
                            baseURL: "https://app.thorbis.com")
        var signedOut = false
        api.onUnauthorized = { signedOut = true }
        await assertRefused(api, LiveRefusal(status: 503, retryAfter: 7))
        await assertRefused(api, LiveRefusal(status: 401))
        XCTAssertFalse(signedOut)
    }

    // MARK: The shared lists

    func testALiveRefreshOfTheListsShowsNoWaitAndNoError() async {
        var fails = false
        var reads = 0
        var sawLoading = false
        var store: Store!
        store = Store { _ in
            reads += 1
            sawLoading = sawLoading || store.loading
            if fails { throw Problem(title: "Broken", status: 500, detail: nil) }
            return ([], [Customer(id: "c", name: "Name \(reads)", archived: false, createdAt: nil)])
        }
        let api = APIClient()
        await store.refresh(api)
        XCTAssertTrue(sawLoading)
        sawLoading = false
        await LiveRefresh.quietly { await store.refresh(api) }
        XCTAssertEqual(store.customerName("c"), "Name 2")
        fails = true
        await LiveRefresh.quietly { await store.refresh(api) }
        XCTAssertFalse(sawLoading)
        XCTAssertFalse(store.loading)
        XCTAssertNil(store.error)
        XCTAssertEqual(store.customerName("c"), "Name 2")
    }

    func testNamesAreReadAgainOnlyAfterACustomerChanged() async {
        var kept: [Set<String>] = []
        let store = Store { _ in
            kept.append(CustomerNameLookup.kept)
            return ([], [Customer(id: "c", name: "Name", archived: false, createdAt: nil)])
        }
        let api = APIClient()
        await store.refresh(api)
        await LiveRefresh.quietly { await store.refresh(api) }
        store.customerChanges += 1
        await LiveRefresh.quietly { await store.refresh(api) }
        await LiveRefresh.quietly { await store.refresh(api) }
        XCTAssertEqual(kept, [[], ["c"], [], ["c"]])
    }

    // MARK: Helpers

    private func assertRefused(_ api: APIClient, _ expected: LiveRefusal, line: UInt = #line) async {
        do {
            _ = try await api.liveChanges(since: nil)
            XCTFail("The line opened", line: line)
        } catch {
            XCTAssertEqual(error as? LiveRefusal, expected, line: line)
        }
    }

    private func until(_ what: String, line: UInt = #line, _ condition: () -> Bool) async {
        for _ in 0..<3000 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
        XCTAssertTrue(condition(), what, line: line)
    }

    private func line() -> (LiveChanges, FakeServer) {
        let server = FakeServer()
        let log = server.log
        return (LiveChanges(pause: { try await log.pause($0) }, connect: { try server.open($0) }), server)
    }
}

/// Stands in for the server: a test says the lines, and the waits pass at once.
@MainActor
private final class FakeServer {
    final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [TimeInterval] = []
        private var silent = false
        private var closed = 0

        var waits: [TimeInterval] { lock.withLock { asked } }
        var closings: Int { lock.withLock { closed } }
        func close() { lock.withLock { closed += 1 } }
        func endSilence() { lock.withLock { silent = true } }

        func pause(_ seconds: TimeInterval) async throws {
            guard seconds == LiveChanges.longestSilence else { lock.withLock { asked.append(seconds) }; return }
            // The count of silence never runs out on its own in a test.
            while !lock.withLock({ () -> Bool in defer { silent = false }; return silent }) {
                try await Task.sleep(for: .milliseconds(5))
            }
        }
    }

    let log = Log()
    var refusals: [any Error] = []
    private(set) var asked: [String?] = []
    private var speak: AsyncThrowingStream<String, Error>.Continuation?
    var waits: [TimeInterval] { log.waits }
    var closed: Int { log.closings }

    func open(_ since: String?) throws -> AsyncThrowingStream<String, Error> {
        asked.append(since)
        if !refusals.isEmpty { throw refusals.removeFirst() }
        let (lines, speak) = AsyncThrowingStream.makeStream(of: String.self, throwing: Error.self)
        let log = self.log
        speak.onTermination = { _ in log.close() }
        self.speak = speak
        return lines
    }

    func say(_ line: String) { speak?.yield(line) }
    func endSilence() { log.endSilence() }
}
