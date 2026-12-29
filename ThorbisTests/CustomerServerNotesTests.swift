import XCTest
@testable import Thorbis

/// The customer notes the whole company reads: `GET` and `POST /v1/customers/{id}/notes`.
@MainActor
final class CustomerServerNotesTests: XCTestCase {
    private let customerID = "00000000-0000-4000-8000-000000000021"
    private let ramon = "00000000-0000-4000-8000-000000000001"
    private let jorge = "00000000-0000-4000-8000-000000000002"

    private func client(_ replies: [URLProtocolFixture.Reply]) -> APIClient {
        APIClient(session: URLProtocolFixture.session(replies), baseURL: "https://app.thorbis.com")
    }

    private func note(_ id: String, _ body: String, by author: String, name: String? = nil) -> String {
        let writer = name.map { #","authorName":"\#($0)""# } ?? ""
        return #"{"id":"\#(id)","customerId":"\#(customerID)","authorUserId":"\#(author)","body":"\#(body)","createdAt":"2026-12-20T17:00:00.000Z"\#(writer)}"#
    }

    private func page(_ notes: [String]) -> String {
        #"{"items":[\#(notes.joined(separator: ","))]}"#
    }

    func testReadsTheCompanysNotesWithTheirWriters() async {
        let api = client([.init(200, page([note("n2", "Dog in back yard", by: jorge, name: "Jorge Alvarez"),
                                           note("n1", "Prefers texts", by: ramon)]))])
        let model = CustomerServerNotes()
        await model.load(customerID, api: api)
        XCTAssertNil(model.error)
        XCTAssertEqual(model.notes?.map(\.id), ["n2", "n1"], "Newest first, as the server sends them")
        XCTAssertEqual(URLProtocolFixture.recorded.first?.url?.path, "/v1/customers/\(customerID)/notes")

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? .gmt
        let locale = Locale(identifier: "en_US")
        let lines = (model.notes ?? []).map { CustomerNoteRules.byline($0, me: ramon, calendar: calendar, locale: locale) }
        XCTAssertEqual(lines, ["Jorge Alvarez · Dec 20, 2026", "You · Dec 20, 2026"])
        // A writer the server has no name for is never shown as an id.
        let stranger = (model.notes ?? []).last.map { CustomerNoteRules.byline($0, me: jorge, calendar: calendar, locale: locale) }
        XCTAssertEqual(stranger, "Dec 20, 2026")
        XCTAssertEqual(CustomerNoteRules.firstLines((model.notes ?? []).map { $0.body }), "Dog in back yard · Prefers texts")
    }

    func testAddingANoteSendsTheWordsAndShowsItFirst() async throws {
        let api = client([.init(200, page([note("n1", "Prefers texts", by: jorge)])),
                          .init(201, note("n2", "Gate sticks", by: ramon))])
        let model = CustomerServerNotes()
        await model.load(customerID, api: api)
        try await model.add("Gate sticks", to: customerID, by: ramon, api: api)
        XCTAssertEqual(model.notes?.map(\.id), ["n2", "n1"])
        let request = try XCTUnwrap(URLProtocolFixture.recorded.last)
        XCTAssertEqual(request.method, "POST")
        let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.body)) as? [String: String]
        XCTAssertEqual(body, ["body": "Gate sticks"], "The customer is in the address, never in the body")
    }

    func testANoteWhoseAnswerWasLostIsNotWrittenTwice() async throws {
        let first = note("n1", "Prefers texts", by: ramon), landed = note("n2", "Gate sticks", by: ramon)
        // The save reached the server and its answer did not; the notes read next already have it.
        let api = client([.init(200, page([first])), .init(502, "{}"), .init(200, page([landed, first]))])
        let model = CustomerServerNotes()
        await model.load(customerID, api: api)
        try await model.add("Gate sticks", to: customerID, by: ramon, api: api)
        XCTAssertEqual(model.notes?.map(\.id), ["n2", "n1"])
        XCTAssertEqual(URLProtocolFixture.recorded.filter { $0.method == "POST" }.count, 1)
    }

    func testFailedFirstReadCannotTurnAnOldIdenticalNoteIntoProofOfSaving() async throws {
        let old = note("old", "Gate sticks", by: ramon)
        let api = client([.init(503, "{}"), .init(502, "{}"), .init(200, page([old])), .init(200, page([old]))])
        let model = CustomerServerNotes()
        await model.load(customerID, api: api)
        XCTAssertNil(model.notes)

        for _ in 0..<2 {
            do {
                try await model.add("Gate sticks", to: customerID, by: ramon, api: api)
                XCTFail("An identical note without a baseline cannot confirm this save")
            } catch {
                XCTAssertEqual(CustomerNoteRules.saveProblem(error), CustomerNoteRules.uncertainSave)
            }
        }
        XCTAssertEqual(model.notes?.map(\.id), ["old"], "The customer can inspect the live notes")
        XCTAssertEqual(URLProtocolFixture.recorded.filter { $0.method == "POST" }.count, 1)
    }

    func testACachedFirstPageAndLiveSecondPageDoNotConfirmAnOldNote() async throws {
        let old = note("old", "Gate sticks", by: ramon)
        let later = note("later", "Prefers texts", by: jorge)
        let api = client([.init(200, page([later])), .init(502), .init(200, page([old, later]))])
        let scope = "partial-notes-" + UUID().uuidString
        api.savedCopyScope = scope
        let path = "/v1/customers/\(customerID)/notes"
        let key = SavedCopies.key(origin: "https://app.thorbis.com", path: path, query: [])
        let first = #"{"items":[],"nextCursor":"next"}"#
        SavedCopyStore.shared.write(Data(first.utf8), scope: scope, key: key)
        SavedCopyStore.shared.waitForQueuedWrites()
        api.knownOffline = true
        let model = CustomerServerNotes()
        await model.load(customerID, api: api)
        XCTAssertEqual(model.notes?.map(\.id), ["later"])
        XCTAssertEqual(URLProtocolFixture.recorded.first?.url?.query, "cursor=next")
        XCTAssertNil(api.savedCopyDate(path), "The last page alone looks live")
        api.knownOffline = false
        do {
            try await model.add("Gate sticks", to: customerID, by: ramon, api: api)
            XCTFail("The first page was not live")
        } catch {
            XCTAssertEqual(CustomerNoteRules.saveProblem(error), CustomerNoteRules.uncertainSave)
        }
        XCTAssertEqual(URLProtocolFixture.recorded.filter { $0.method == "POST" }.count, 1)
    }

    func testADelayedFirstReadCannotEraseASavedNoteOrConfirmAnotherSave() async throws {
        let gate = URLProtocolFixture.Gate()
        defer { gate.release() }
        let saved = note("new", "Gate sticks", by: ramon)
        let api = client([.init(200, page([]), gate: gate), .init(201, saved),
                          .init(502), .init(200, page([saved]))])
        let model = CustomerServerNotes()
        let first = Task { @MainActor in await model.load(customerID, api: api) }
        for _ in 0..<300 where URLProtocolFixture.recorded.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(URLProtocolFixture.recorded.count, 1)
        try await model.add("Gate sticks", to: customerID, by: ramon, api: api)
        gate.release()
        await first.value
        XCTAssertEqual(model.notes?.map(\.id), ["new"])
        do {
            try await model.add("Gate sticks", to: customerID, by: ramon, api: api)
            XCTFail("The delayed first read cannot prove the second save landed")
        } catch {
            XCTAssertEqual(CustomerNoteRules.saveProblem(error), CustomerNoteRules.uncertainSave)
        }
    }

    func testReopeningTheEditorDoesNotStartASecondNoteSave() async throws {
        let gate = URLProtocolFixture.Gate()
        defer { gate.release() }
        let api = client([.init(200, page([])), .init(201, note("new", "Gate sticks", by: ramon), gate: gate)])
        let model = CustomerServerNotes()
        await model.load(customerID, api: api)
        let first = Task { @MainActor in
            try await model.add("Gate sticks", to: customerID, by: ramon, api: api)
        }
        for _ in 0..<300 where URLProtocolFixture.recorded.count < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(URLProtocolFixture.recorded.count, 2)
        do {
            try await model.add("Gate sticks", to: customerID, by: ramon, api: api)
            XCTFail("The first save is still running")
        } catch {
            XCTAssertTrue(CustomerNoteRules.saveProblem(error).contains("still saving"))
        }
        gate.release()
        try await first.value
        XCTAssertEqual(URLProtocolFixture.recorded.filter { $0.method == "POST" }.count, 1)
        XCTAssertEqual(model.notes?.map(\.id), ["new"])
    }

    func testARefusalToReadAfterALostWriteStillMeansTheWriteIsUncertain() async throws {
        let denied = URLProtocolFixture.Reply(403, #"{"title":"Forbidden","status":403}"#)
        let api = client([.init(200, page([])), .init(502, "{}"), denied, denied])
        let model = CustomerServerNotes()
        await model.load(customerID, api: api)
        for _ in 0..<2 {
            do {
                try await model.add("Gate sticks", to: customerID, by: ramon, api: api)
                XCTFail("The write was never confirmed")
            } catch {
                XCTAssertEqual(CustomerNoteRules.saveProblem(error), CustomerNoteRules.uncertainSave)
            }
        }
        XCTAssertEqual(URLProtocolFixture.recorded.filter { $0.method == "POST" }.count, 1)
    }

    func testSharedNoteSaveWordsDistinguishARefusalFromALostAnswer() {
        let refused = Problem(title: "Forbidden", status: 403, detail: nil)
        XCTAssertTrue(CustomerNoteRules.saveProblem(refused).hasPrefix("The note was not saved."))
        for error in [URLError(.timedOut) as Error, CancellationError(), Problem(title: "Timeout", status: 408, detail: nil)] {
            let message = CustomerNoteRules.saveProblem(error)
            XCTAssertTrue(message.contains("Check"))
            XCTAssertTrue(message.contains("before adding"))
            XCTAssertFalse(message.contains("not saved"))
        }
    }

    func testARefusedNoteIsNotLookedFor() async {
        let api = client([.init(200, page([])), .init(403, #"{"title":"Forbidden","status":403}"#)])
        let model = CustomerServerNotes()
        await model.load(customerID, api: api)
        do {
            try await model.add("Gate sticks", to: customerID, by: ramon, api: api)
            XCTFail("A refusal is an error")
        } catch {}
        XCTAssertEqual(URLProtocolFixture.recorded.count, 2, "Refused is refused: there is nothing to look for")
        XCTAssertEqual(model.notes, [])
    }

    func testOnlyANewNoteInTheSameWordsByTheSamePersonCountsAsSaved() throws {
        let known = try JSONDecoder().decode(CustomerNoteRecord.self, from: Data(note("n1", "Gate sticks", by: ramon).utf8))
        let other = try JSONDecoder().decode(CustomerNoteRecord.self, from: Data(note("n2", "Gate sticks", by: jorge).utf8))
        XCTAssertNil(CustomerNoteRules.landed("Gate sticks", by: ramon, in: [other, known], known: ["n1"]))
        XCTAssertEqual(CustomerNoteRules.landed("Gate sticks", by: ramon, in: [other, known], known: [])?.id, "n1")
        XCTAssertNil(CustomerNoteRules.landed("Gate sticks", by: nil, in: [known], known: []))
    }
}
