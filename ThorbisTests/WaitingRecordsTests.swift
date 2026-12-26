import XCTest
@testable import Thorbis

/// What waits on this phone shows in its lists and opens, and the server is never asked about it.
@MainActor
final class WaitingRecordsTests: XCTestCase {
    private let org = "019f0000-0000-7000-8000-000000000001"
    private let customerID = "019f0000-0000-7000-8000-0000000000c1"
    private let jobID = "019f0000-0000-7000-8000-0000000000d1"
    private let known = "019f0000-0000-7000-8000-0000000000e1"
    private let server = "019f0000-0000-7000-8000-0000000000f1"

    private func entry(_ id: String, _ action: OutboxEntry.Action, state: OutboxEntry.State = .pending, at time: Double = 1_800_000_000) -> OutboxEntry {
        OutboxEntry(id: id, deviceId: "device", actorId: "u1", organizationId: org, policyVersion: 1,
                    createdAt: Date(timeIntervalSince1970: time), action: action, state: state)
    }
    private var customer: OutboxEntry {
        entry(customerID, .newCustomer(NewCustomerPayload(NewCustomerRequest(name: "Daniele Marlowe", phone: "(916) 555-0177"))))
    }
    private var job: OutboxEntry { entry(jobID, .newJob(NewJobPayload(FieldJobCreate(customerId: customerID, title: "AC not cooling")))) }
    private func client(_ entries: [OutboxEntry], sentAs: [String: String] = [:], _ replies: [URLProtocolFixture.Reply] = []) -> APIClient {
        let api = APIClient(session: URLProtocolFixture.session(replies), baseURL: "https://app.thorbis.com")
        api.waiting = WaitingRecords(entries, sentAs: sentAs)
        return api
    }
    private func jobRow(_ id: String, title: String = "Water heater", customer: String? = nil) -> String {
        #"{"id":"\#(id)","organizationId":"\#(org)","customerId":"\#(customer ?? known)","title":"\#(title)","status":"scheduled","scheduledFor":"2026-12-27T17:00:00.000Z","createdAt":"2026-12-26T12:00:00.000Z","updatedAt":"2026-12-26T12:00:00.000Z"}"#
    }
    private var calls: [String] { URLProtocolFixture.recorded.map { "\($0.method ?? "") \($0.url?.path ?? "")" } }

    // MARK: Opening

    func testANewCustomerAndItsJobOpenWithoutAskingTheServer() async throws {
        let property = entry("p1", .newProperty(.init(customerId: customerID, location: FieldLocationCreate(label: "Home", kind: "service", address: "412 Birchwood Ln"))))
        let time = entry("s1", .schedule(SchedulePayload(jobId: jobID, request: FieldScheduleRequest(scheduledFor: "2026-12-28T17:00:00.000Z"))))
        let tech = entry("a1", .assign(AssignPayload(jobId: jobID, userId: "u2")))
        let api = client([customer, property, job, time, tech])

        let opened = try await api.fieldCustomer(customerID)
        XCTAssertEqual(opened.name, "Daniele Marlowe")
        XCTAssertEqual(opened.phone, "(916) 555-0177")
        let places = try await api.fieldLocations(customerID)
        XCTAssertEqual(places.map(\.address), ["412 Birchwood Ln"])
        let people = try await api.fieldContacts(customerID)
        XCTAssertTrue(people.isEmpty)
        let booked = try await api.fieldJob(jobID)
        XCTAssertEqual(booked.title, "AC not cooling")
        XCTAssertEqual(booked.status, "scheduled")
        XCTAssertEqual(booked.scheduledFor, "2026-12-28T17:00:00.000Z")
        XCTAssertEqual(booked.assignedToUserId, "u2")
        XCTAssertEqual(booked.allowedTransitions?.contains("en_route"), true, "The first step can be taken right away")
        let notes = try await api.fieldNotes(jobID)
        XCTAssertTrue(notes.isEmpty)
        XCTAssertTrue(calls.isEmpty)
        XCTAssertNotNil(api.savedCopyDate("/v1/jobs/\(jobID)"), "It reads as a copy saved on this phone")
    }

    func testAnythingElseAboutARecordThatIsOnlyHereReadsAsNoSignal() async throws {
        let api = client([customer, job])
        for request in [{ _ = try await api.addFieldNote(self.jobID, body: "Gate code") },
                        { _ = try await api.fieldJob(self.jobID, requireFresh: true) },
                        { _ = try await api.createFieldJob(FieldJobCreate(customerId: self.customerID, title: "Second visit"), key: "k") }] as [() async throws -> Void] {
            do {
                try await request()
                XCTFail("The server has never seen it")
            } catch {
                XCTAssertTrue(error.isConnectivityFailure, "Screens keep the change for later, as they do without signal")
                XCTAssertEqual((error as? Problem)?.neverSent, true)
                XCTAssertEqual(error.plainMessage(subject: "this job").contains(jobID), false)
            }
        }
        XCTAssertTrue(calls.isEmpty)
        XCTAssertEqual(WaitingRecords.notSent.errorDescription, WaitingRecords.notSentWords)
    }

    // MARK: Lists

    func testListsGainWhatWaitsOnTheirFirstPageOnly() async throws {
        let first = #"{"items":[\#(jobRow(known))],"nextCursor":"more"}"#, last = #"{"items":[\#(jobRow(server))]}"#
        let api = client([customer, job], [.init(200, first), .init(200, last)])
        let jobs = try await api.jobs()
        XCTAssertEqual(jobs.map(\.id), [jobID, known, server], "The newest first, and only once")
    }

    func testAListOfOneCustomersJobsGainsOnlyTheirs() async throws {
        let api = client([job], [.init(200, #"{"items":[\#(jobRow(known))]}"#), .init(200, #"{"items":[]}"#)])
        let query = { (id: String) in [URLQueryItem(name: "customerId", value: id)] }
        let theirs: APIPageProbe = try await api.send("GET", "/v1/jobs", queryItems: query(known))
        XCTAssertEqual(theirs.items.map(\.id), [known])
        let mine: APIPageProbe = try await api.send("GET", "/v1/jobs", queryItems: query(customerID))
        XCTAssertEqual(mine.items.map(\.id), [jobID])
    }

    func testAChangeThatWaitsShowsInTheListAndOnTheCustomer() async throws {
        let edit = entry("e1", .customerEdit(.init(customerId: known, update: EditCustomerUpdate(name: "Marlowe Rentals", phone: .clear))))
        let time = entry("s1", .schedule(SchedulePayload(jobId: server, request: FieldScheduleRequest(scheduledFor: nil))))
        let row = #"{"id":"\#(known)","organizationId":"\#(org)","name":"Marlowe","phone":"555","email":"d@marlowe.example","archived":false,"createdAt":"2026-12-26T12:00:00.000Z","updatedAt":"2026-12-26T12:00:00.000Z"}"#
        let api = client([edit, time], [.init(200, row), .init(200, #"{"items":[\#(row)]}"#), .init(200, #"{"items":[\#(jobRow(server))]}"#)])
        let opened = try await api.fieldCustomer(known)
        XCTAssertEqual(opened.name, "Marlowe Rentals")
        XCTAssertNil(opened.phone)
        XCTAssertEqual(opened.email, "d@marlowe.example")
        let customers = try await api.customers()
        XCTAssertEqual(customers.map(\.name), ["Marlowe Rentals"])
        let jobs = try await api.jobs()
        XCTAssertNil(jobs[0].scheduledFor)
    }

    func testTheQueueReadsTheServersOwnAnswer() async throws {
        let edit = entry("e1", .customerEdit(.init(customerId: known, update: EditCustomerUpdate(name: "Marlowe Rentals"))))
        let api = client([customer, edit], [.init(200, #"{"items":[{"id":"\#(known)","name":"Marlowe"}]}"#), .init(404)])
        let customers = try await WaitingRecords.$serverOnly.withValue(true) { try await api.customers() }
        XCTAssertEqual(customers.map(\.name), ["Marlowe"])
        do {
            _ = try await WaitingRecords.$serverOnly.withValue(true) { try await api.fieldCustomer(customerID) }
            XCTFail("The server doesn't have it")
        } catch { XCTAssertEqual((error as? Problem)?.status, 404) }
    }

    // MARK: Another id

    func testAScreenOpenedBeforeTheRecordWasSentKeepsWorking() async throws {
        let api = client([], sentAs: [jobID: server], [.init(200, jobRow(server)), .init(200, #"{"items":[\#(jobRow(server))]}"#)])
        let opened = try await api.fieldJob(jobID)
        XCTAssertEqual(calls, ["GET /v1/jobs/\(server)"])
        XCTAssertEqual(opened.id, jobID, "The screen asked with the id it knows")
        let jobs = try await api.jobs()
        XCTAssertEqual(jobs.map(\.id), [server], "A list nobody asked for by that id reads as the server sent it")
    }

    func testWorkSavedForAJobIsFoundUnderTheIdItWasOpenedWith() {
        let sent = WaitingRecords([], sentAs: [jobID: server])
        XCTAssertTrue(sent.same(server, jobID))
        XCTAssertTrue(sent.same(jobID, server))
        XCTAssertFalse(sent.same(jobID, known))
    }

    func testARequestNamesTheRecordTheWayTheServerDoes() async throws {
        let api = client([], sentAs: [customerID: server], [.init(201, jobRow(known, customer: server))])
        let made = try await api.createFieldJob(FieldJobCreate(customerId: customerID, title: "Water heater"), key: "k")
        let body = try XCTUnwrap(URLProtocolFixture.recorded.first?.body)
        XCTAssertEqual((try JSONSerialization.jsonObject(with: body) as? [String: String])?["customerId"], server)
        XCTAssertEqual(made.customerId, customerID, "The form still sees its own customer")
    }

    func testWithNothingWaitingAnAnswerIsLeftAlone() async throws {
        XCTAssertTrue(WaitingRecords([entry("n1", .note(.init(jobId: known, body: "On site")))]).isEmpty)
        let page = Data(#"{"items":[]}"#.utf8)
        XCTAssertEqual(WaitingRecords().adding(to: page, "/v1/jobs", query: [], cursor: nil), page)
    }

    // MARK: Words

    func testTheNoteSaysWhetherItIsOnItsWay() {
        let waiting = WaitingRecords([customer, entry(jobID, job.action, state: .held)])
        XCTAssertEqual(waiting.note(for: customerID), "Waiting to send")
        XCTAssertEqual(waiting.note(for: jobID), "Not sent. Open Saved work to see why.")
        XCTAssertNil(waiting.note(for: known))
        XCTAssertNil(waiting.note(for: nil))
        XCTAssertEqual(waiting.mark(for: customerID), "Waiting to send")
        XCTAssertEqual(waiting.mark(for: jobID), "Not sent", "A list row has room for two words")
    }

    func testATimeATechOrAnEditThatWaitsIsSaidOnTheRecordItChanges() {
        let time = OutboxEntry.Action.schedule(SchedulePayload(jobId: server, request: FieldScheduleRequest(scheduledFor: "2026-12-27T17:00:00.000Z")))
        let tech = OutboxEntry.Action.assign(AssignPayload(jobId: server, userId: "u2"))
        XCTAssertEqual(WaitingRecords([entry("s1", time)]).note(for: server), "The new time is waiting to send")
        XCTAssertEqual(WaitingRecords([entry("a1", tech)]).note(for: server), "The new tech is waiting to send")
        let both = WaitingRecords([entry("s1", time), entry("a1", tech)])
        XCTAssertEqual(both.note(for: server), "Your changes are waiting to send")
        XCTAssertEqual(both.mark(for: server), "Waiting to send")
        XCTAssertNil(both.note(for: jobID))
        let edit = entry("e1", .customerEdit(.init(customerId: known, update: EditCustomerUpdate(phone: .clear))))
        XCTAssertEqual(WaitingRecords([edit]).note(for: known), "Your changes are waiting to send")
        XCTAssertNil(WaitingRecords([entry("s1", time, state: .rejected("Moved by the office."))]).note(for: server),
                     "A refused time is not shown, so nothing about the job waits")
    }

    // MARK: The app's lists

    func testSendingANewJobDoesNotConfirmAnEditOrVisitStillInReview() async throws {
        var attempted = job
        attempted.attempted = true
        let title = entry("e1", .edit(.init(jobId: jobID, title: "Another title", notes: "Waiting note")))
        let tech = entry("a1", .assign(.init(jobId: jobID, userId: "u2")))
        let store = Store()
        let api = client([attempted, title, tech])
        let waiting = WaitingRecords([attempted, title, tech])
        let opened = try await api.fieldJob(jobID)
        XCTAssertEqual(opened.title, "Another title")
        XCTAssertEqual(opened.notes, "Waiting note")
        XCTAssertEqual(waiting.base(for: opened).title, "AC not cooling")
        XCTAssertNil(waiting.base(for: opened).notes)
        XCTAssertNil(waiting.base(for: opened).assignedToUserId)
        store.show(waiting)
        XCTAssertEqual(store.jobs.first?.title, "Another title")
        XCTAssertEqual(store.jobs.first?.assignedToUserId, "u2")

        // The creation reached an older server, which gave it another id. The other two
        // changes were queued separately after the original send lost its reply.
        store.recordSent(jobID, as: server)
        let ids = [jobID: server]
        var laterTitle = title
        laterTitle.action = title.action.naming(ids)
        var laterTech = tech
        laterTech.action = tech.action.naming(ids)
        store.show(WaitingRecords([laterTitle, laterTech], sentAs: ids))
        XCTAssertEqual(store.jobs.map(\.id), [server])
        XCTAssertEqual(store.jobs.first?.title, "Another title")
        XCTAssertEqual(store.confirmedJob(jobID)?.title, "AC not cooling")
        XCTAssertNil(store.confirmedJob(jobID)?.assignedToUserId)

        laterTitle.state = .rejected("Check the job")
        laterTech.state = .rejected("Check the tech")
        store.show(WaitingRecords([laterTitle, laterTech], sentAs: ids))
        XCTAssertEqual(store.jobs.first?.title, "AC not cooling")
        XCTAssertNil(store.jobs.first?.assignedToUserId)
        store.show(WaitingRecords([], sentAs: ids))
        XCTAssertEqual(store.jobs.first?.title, "AC not cooling")
        XCTAssertNil(store.jobs.first?.assignedToUserId)
    }

    func testTheListsShowARecordOnceBeforeDuringAndAfterItIsSent() async {
        var answer: ([Job], [Customer]) = ([Job(id: known, customerId: nil, title: "Water heater", status: "scheduled", createdAt: nil, updatedAt: nil, allowedTransitions: nil)], [])
        let store = Store { _ in answer }
        store.show(WaitingRecords([customer, job]))
        XCTAssertEqual(store.jobs.map(\.id), [jobID])
        await store.refresh(APIClient())
        XCTAssertEqual(store.jobs.map(\.id), [jobID, known])
        XCTAssertEqual(store.customers.map(\.name), ["Daniele Marlowe"])

        // Sent, and kept by the server under its own id: the row stays without a gap.
        store.recordSent(jobID, as: server)
        store.show(WaitingRecords([], sentAs: [jobID: server]))
        XCTAssertEqual(store.jobs.map(\.id), [server, known])

        answer.0.insert(Job(id: server, customerId: nil, title: "AC not cooling", status: "scheduled", createdAt: nil, updatedAt: nil, allowedTransitions: nil), at: 0)
        await store.refresh(APIClient())
        XCTAssertEqual(store.jobs.map(\.id), [server, known], "The server's row takes its place, never beside it")
    }

    func testARecordSentWhileAListIsBeingReadStaysInIt() async {
        var resume: CheckedContinuation<([Job], [Customer]), Error>?
        let store = Store { _ in try await withCheckedThrowingContinuation { resume = $0 } }
        store.show(WaitingRecords([job]))
        let reading = Task { await store.refresh(APIClient()) }
        while resume == nil { await Task.yield() }
        store.recordSent(jobID, as: jobID)
        store.show(WaitingRecords())
        resume?.resume(returning: ([], []))
        _ = await reading.value
        XCTAssertEqual(store.jobs.map(\.id), [jobID])
    }
}

private struct APIPageProbe: Decodable {
    struct Row: Decodable { let id: String }
    let items: [Row]
}
