import XCTest
@testable import Thorbis

/// Records made without signal: they go in order, name each other rightly, and are never made twice.
@MainActor
final class OutboxRecordsTests: XCTestCase {
    private let actor = "019f0000-0000-7000-8000-000000000011"
    private let org = "019f0000-0000-7000-8000-000000000001"
    private let otherJob = "019f0000-0000-7000-8000-0000000000b1"
    /// The ids an older server gives by itself.
    private let serverCustomer = "019f0000-0000-7000-8000-00000000c001"
    private let serverJob = "019f0000-0000-7000-8000-00000000d001"
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("outbox-records-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func outbox() -> FieldOutbox {
        let box = FieldOutbox(directory: directory, defaults: UserDefaults(suiteName: "outbox.\(UUID().uuidString)")!)
        box.bind(actorID: actor, organizationID: org)
        return box
    }

    /// The app's own wiring (App.swift): what waits is known to every request.
    private func api(_ replies: [URLProtocolFixture.Reply], for box: FieldOutbox) -> APIClient {
        let api = APIClient(session: URLProtocolFixture.session(replies), baseURL: "https://app.thorbis.com")
        api.waiting = box.waitingRecords
        box.onWaitingRecords = { [weak api] in api?.waiting = $0 }
        return api
    }

    private func newCustomer(_ name: String = "Daniele Marlowe") -> OutboxEntry.Action {
        .newCustomer(NewCustomerPayload(NewCustomerRequest(name: name, phone: "(916) 555-0177", address: "412 Birchwood Ln")))
    }
    private func newJob(for customer: String, at location: String? = nil) -> OutboxEntry.Action {
        .newJob(NewJobPayload(FieldJobCreate(customerId: customer, title: "AC not cooling", locationId: location, notes: "Side gate")))
    }
    private func outcome(_ entry: OutboxEntry, _ status: String = "applied", id: String? = nil, category: String? = nil, detail: String? = nil) -> String {
        let more = [category.map { #","category":"\#($0)""# }, detail.map { #","detail":"\#($0)""# },
                    status == "rejected" ? nil : #","result":{"id":"\#(id ?? entry.id)"}"#].compactMap { $0 }.joined()
        return #"{"commandId":"\#(entry.id)","status":"\#(status)"\#(more)}"#
    }
    private func answer(_ outcomes: String...) -> URLProtocolFixture.Reply { .init(200, #"{"outcomes":[\#(outcomes.joined(separator: ","))]}"#) }
    private func customer(_ id: String, name: String = "Daniele Marlowe", madeAt: Date = Date()) -> String {
        #"{"id":"\#(id)","organizationId":"\#(org)","name":"\#(name)","phone":"916-555-0177","address":"412 Birchwood Ln","archived":false,"createdAt":"\#(WaitingRecords.stamp(madeAt))","updatedAt":"\#(WaitingRecords.stamp(madeAt))"}"#
    }
    private func job(_ id: String, customer: String, status: String = "scheduled", scheduledFor: String? = nil) -> String {
        let time = scheduledFor.map { #""scheduledFor":"\#($0)","# } ?? ""
        return #"{"id":"\#(id)","organizationId":"\#(org)","customerId":"\#(customer)","title":"AC not cooling","notes":"Side gate",\#(time)"status":"\#(status)","createdAt":"\#(WaitingRecords.stamp(Date()))","updatedAt":"\#(WaitingRecords.stamp(Date()))"}"#
    }
    private var calls: [String] { URLProtocolFixture.recorded.map { "\($0.method ?? "") \($0.url?.path ?? "")" } }
    private func body(_ index: Int) throws -> [String: Any] {
        let data = try XCTUnwrap(URLProtocolFixture.recorded[index].body)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
    private func commands(_ index: Int) throws -> [[String: Any]] { try XCTUnwrap(body(index)["commands"] as? [[String: Any]]) }

    // MARK: Order

    func testANewCustomerItsJobAndTheWorkOnItGoInOrderEachUnderItsOwnId() async throws {
        let box = outbox()
        let key = NewRecordKey<String>().value
        let made = try XCTUnwrap(box.enqueue(newCustomer(), policyVersion: 4, id: key))
        let job = try XCTUnwrap(box.enqueue(newJob(for: made.id), policyVersion: 4))
        let note = try XCTUnwrap(box.enqueue(.note(.init(jobId: job.id, body: "Gate code 4417")), policyVersion: 4))
        let step = try XCTUnwrap(box.enqueue(.progress(.init(jobId: job.id, to: "en_route")), policyVersion: 4))
        XCTAssertEqual(made.id, key, "The form's key is the record's id, so an earlier try from the form is the same record")

        await box.drain(api: api([answer(outcome(made)), answer(outcome(job)), answer(outcome(note), outcome(step))], for: box), useCommandEndpoint: true)

        XCTAssertTrue(box.entries.isEmpty)
        XCTAssertTrue(box.waitingRecords.isEmpty)
        XCTAssertEqual(calls, ["POST /v1/commands", "POST /v1/commands", "POST /v1/commands"])
        XCTAssertEqual(try commands(0).map { $0["command"] as? String }, ["customers.create"], "Nothing that needs a record shares its batch")
        XCTAssertEqual(try commands(0).first?["commandId"] as? String, key)
        let customer = try XCTUnwrap(try commands(0).first?["payload"] as? [String: String])
        XCTAssertEqual(customer, ["name": "Daniele Marlowe", "phone": "(916) 555-0177", "address": "412 Birchwood Ln"],
                       "customers.create is a strict object: nothing but what was typed")
        XCTAssertEqual(try commands(1).first?["payload"] as? [String: String], ["customerId": key, "title": "AC not cooling", "notes": "Side gate"])
        XCTAssertEqual(try commands(2).map { $0["command"] as? String }, ["jobs.addNote", "jobs.progress"])
        XCTAssertEqual((try commands(2).last?["payload"] as? [String: String])?["jobId"], job.id)
    }

    func testAServerThatGivesItsOwnIdsIsFollowedByEverythingBehind() async throws {
        let box = outbox()
        let made = try XCTUnwrap(box.enqueue(newCustomer(), policyVersion: 1))
        let job = try XCTUnwrap(box.enqueue(newJob(for: made.id), policyVersion: 1))
        let note = try XCTUnwrap(box.enqueue(.note(.init(jobId: job.id, body: "Gate code 4417")), policyVersion: 1))
        let api = api([
            answer(outcome(made, id: serverCustomer)),
            // The server that is live has never heard of a job from the queue.
            answer(outcome(job, "rejected", category: "validation", detail: "unknown command jobs.create")),
            .init(201, self.job(serverJob, customer: serverCustomer)),
            answer(outcome(note)),
        ], for: box)

        await box.drain(api: api, useCommandEndpoint: true)

        XCTAssertTrue(box.entries.isEmpty)
        XCTAssertEqual(calls, ["POST /v1/commands", "POST /v1/commands", "POST /v1/jobs", "POST /v1/commands"])
        XCTAssertEqual((try commands(1).first?["payload"] as? [String: String])?["customerId"], serverCustomer)
        XCTAssertEqual(URLProtocolFixture.recorded[2].header("Idempotency-Key"), job.id, "The ordinary route gets the same key")
        XCTAssertEqual(try body(2)["customerId"] as? String, serverCustomer)
        XCTAssertEqual((try commands(3).first?["payload"] as? [String: String])?["jobId"], serverJob)
        XCTAssertEqual(box.waitingRecords.current(job.id), serverJob)
        XCTAssertEqual(outbox().waitingRecords.current(made.id), serverCustomer, "A screen or a photo can still name the old id after a restart")
        XCTAssertEqual(box.enqueue(.note(.init(jobId: job.id, body: "Dog on site")), policyVersion: 1)?.jobID, serverJob)
    }

    func testWithoutOfflineSyncTheOrdinaryRoutesAreUsedWithTheSameKeys() async throws {
        let box = outbox()
        let made = try XCTUnwrap(box.enqueue(newCustomer(), policyVersion: 1))
        box.enqueue(.newProperty(.init(customerId: made.id, location: FieldLocationCreate(label: "Home", kind: "service", address: "412 Birchwood Ln"))), policyVersion: 1)
        box.enqueue(.newContact(.init(customerId: made.id, contact: FieldContactCreate(name: "Mike Reyes", role: "On site"))), policyVersion: 1)
        let property = #"{"id":"p1","organizationId":"\#(org)","customerId":"\#(serverCustomer)","label":"Home","kind":"service","address":"412 Birchwood Ln","createdAt":"2026-12-26T12:00:00Z","updatedAt":"2026-12-26T12:00:00Z"}"#
        let contact = #"{"id":"c1","organizationId":"\#(org)","customerId":"\#(serverCustomer)","name":"Mike Reyes","role":"On site","primary":false,"createdAt":"2026-12-26T12:00:00Z","updatedAt":"2026-12-26T12:00:00Z"}"#

        await box.drain(api: api([.init(201, customer(serverCustomer)), .init(201, property), .init(201, contact)], for: box), useCommandEndpoint: false)

        XCTAssertTrue(box.entries.isEmpty)
        XCTAssertEqual(calls, ["POST /v1/customers", "POST /v1/customers/\(serverCustomer)/locations", "POST /v1/customers/\(serverCustomer)/contacts"])
        XCTAssertEqual(URLProtocolFixture.recorded[0].header("Idempotency-Key"), made.id)
        XCTAssertEqual(try body(1) as? [String: String], ["label": "Home", "kind": "service", "address": "412 Birchwood Ln"])
    }

    func testOtherWorkStillGoesWhileANewCustomerCannot() async throws {
        let box = outbox()
        let made = try XCTUnwrap(box.enqueue(newCustomer(), policyVersion: 1))
        let job = try XCTUnwrap(box.enqueue(newJob(for: made.id), policyVersion: 1))
        let note = try XCTUnwrap(box.enqueue(.note(.init(jobId: otherJob, body: "On site")), policyVersion: 1))
        let failed = outcome(made, "rejected", category: "internal", detail: "try later")

        await box.drain(api: api([answer(failed, outcome(note))], for: box), useCommandEndpoint: true)

        XCTAssertEqual(box.pending.map(\.id), [made.id, job.id], "The job waits for its customer; the other job's note went")
        XCTAssertEqual(calls.count, 1)
    }

    // MARK: Refused

    func testARefusedCustomerKeepsWhatWasMadeForItAndTheReviewCanSayWhy() async throws {
        let box = outbox()
        let made = try XCTUnwrap(box.enqueue(newCustomer(), policyVersion: 1))
        let job = try XCTUnwrap(box.enqueue(newJob(for: made.id), policyVersion: 1))
        let note = try XCTUnwrap(box.enqueue(.note(.init(jobId: job.id, body: "Gate code")), policyVersion: 1))
        let other = try XCTUnwrap(box.enqueue(.note(.init(jobId: otherJob, body: "On site")), policyVersion: 1))
        let refused = outcome(made, "rejected", category: "validation", detail: "Enter a name.")

        await box.drain(api: api([answer(refused, outcome(other))], for: box), useCommandEndpoint: true)

        XCTAssertEqual(box.entries.map(\.id), [made.id, job.id, note.id])
        XCTAssertEqual(box.entries.map(\.state), [.rejected("Enter a name."), .held, .held])
        let held = box.entries[2]
        XCTAssertEqual(box.entries.inFront(of: held)?.id, made.id, "The note waits for the job, and the job for the customer")
        XCTAssertEqual(box.waitingRecords.note(for: job.id), WaitingRecords.reviewWords)
        let later = try XCTUnwrap(box.enqueue(.note(.init(jobId: job.id, body: "Dog on site")), policyVersion: 1))
        XCTAssertEqual(later.state, .held, "Work added after the refusal waits too")
        XCTAssertEqual(box.entries.discardWords(box.entries[0], files: 2),
                       "New customer Daniele Marlowe was never saved in Thorbis and is removed from this phone. What you saved for it goes too: New job AC not cooling, Note, Note and 2 photos and files.")

        box.dismiss(box.entries[0])
        XCTAssertTrue(box.entries.isEmpty, "Nothing made for it could ever be sent")
    }

    func testCorrectingARefusedCustomerSendsItAndWhatWaitedForIt() async throws {
        let box = outbox()
        let made = try XCTUnwrap(box.enqueue(newCustomer(), policyVersion: 1))
        let job = try XCTUnwrap(box.enqueue(newJob(for: made.id), policyVersion: 1))
        await box.drain(api: api([answer(outcome(made, "rejected", category: "validation", detail: "Check the email."))], for: box), useCommandEndpoint: true)
        XCTAssertEqual(box.entries.map(\.state), [.rejected("Check the email."), .held])

        let edit = EditCustomerUpdate(name: "Daniele Marlowe Jr", email: .value("d@marlowe.example"))
        XCTAssertEqual(box.enqueue(.customerEdit(.init(customerId: made.id, update: edit)), policyVersion: 1)?.id, made.id)
        XCTAssertEqual(box.pending.map(\.id), [made.id, job.id])

        await box.drain(api: api([answer(outcome(made)), answer(outcome(job))], for: box), useCommandEndpoint: true)
        XCTAssertTrue(box.entries.isEmpty)
        let sent = try XCTUnwrap(try commands(0).first?["payload"] as? [String: String])
        XCTAssertEqual(sent["name"], "Daniele Marlowe Jr")
        XCTAssertEqual(sent["email"], "d@marlowe.example")
    }

    // MARK: Never twice

    func testTheSameFormSavedTwiceIsOneRecord() throws {
        let box = outbox(), key = NewRecordKey<String>().value
        let first = try XCTUnwrap(box.enqueue(newCustomer(), policyVersion: 1, id: key))
        XCTAssertEqual(box.enqueue(newCustomer(), policyVersion: 1, id: key), first)
        XCTAssertEqual(box.entries.count, 1)
    }

    func testAFormsTryThatMayHaveArrivedIsLookedForBeforeItIsSentAgain() async throws {
        let started = Date()
        // The server took this phone's id, kept the customer under its own, or never got it.
        for (replies, expected, sentAs) in [
            ([.init(200, "THIS")], ["GET /v1/customers/ID"], nil),
            ([.init(404), .init(200, #"{"items":[\#(customer(serverCustomer))],"nextCursor":"more"}"#), .init(200, #"{"items":[\#(customer("old", name: "Old", madeAt: .distantPast))]}"#)],
             ["GET /v1/customers/ID", "GET /v1/customers", "GET /v1/customers"], serverCustomer),
            ([.init(404), .init(200, #"{"items":[]}"#), .init(201, "THIS")], ["GET /v1/customers/ID", "GET /v1/customers", "POST /v1/customers"], nil),
        ] as [([URLProtocolFixture.Reply], [String], String?)] {
            let box = outbox()
            let made = try XCTUnwrap(box.enqueue(newCustomer(), policyVersion: 1, attemptedSince: started))
            let answers = replies.map { $0.body == "THIS" ? URLProtocolFixture.Reply($0.status, customer(made.id)) : $0 }

            await box.drain(api: api(answers, for: box), useCommandEndpoint: true)

            XCTAssertTrue(box.entries.isEmpty)
            XCTAssertEqual(calls, expected.map { $0.replacingOccurrences(of: "ID", with: made.id) })
            XCTAssertEqual(box.waitingRecords.current(made.id), sentAs ?? made.id)
            if expected.last?.hasPrefix("POST") == true {
                XCTAssertEqual(URLProtocolFixture.recorded.last?.header("Idempotency-Key"), made.id)
            }
            box.clearAll()
        }
    }

    func testACreateWhoseAnswerWasLostIsLookedForOnTheOrdinaryRoute() async throws {
        let box = outbox()
        let made = try XCTUnwrap(box.enqueue(newCustomer(), policyVersion: 1))
        await box.drain(api: api([URLProtocolFixture.timedOut], for: box), useCommandEndpoint: true)
        XCTAssertEqual(box.pending.map(\.attempted), [true])

        // Offline sync was switched off for the workspace in between.
        await box.drain(api: api([.init(404), .init(200, #"{"items":[\#(customer(serverCustomer))]}"#)], for: box), useCommandEndpoint: false)

        XCTAssertTrue(box.entries.isEmpty)
        XCTAssertEqual(calls, ["GET /v1/customers/\(made.id)", "GET /v1/customers"])
        XCTAssertEqual(box.waitingRecords.current(made.id), serverCustomer)
    }

    func testALookThatGetsNoAnswerKeepsTheRecordWaiting() async throws {
        let box = outbox()
        let made = try XCTUnwrap(box.enqueue(newCustomer(), policyVersion: 1, attemptedSince: Date()))
        await box.drain(api: api([URLProtocolFixture.offline], for: box), useCommandEndpoint: true)
        XCTAssertEqual(box.pending.map(\.id), [made.id])
        XCTAssertEqual(calls, ["GET /v1/customers/\(made.id)"])
    }

    // MARK: Changes that go into one still waiting

    func testAnOpenJobKeepsAnEditFoldedIntoItsCreationAndASubsequentEditUnderTheServersID() async throws {
        let box = outbox()
        let made = try XCTUnwrap(box.enqueue(newJob(for: serverCustomer), policyVersion: 1))
        var detail = JobDetailRecord(confirmed: try XCTUnwrap(box.waitingRecords.jobs.first))
        let delivery = box.deliveredEdits.sink { [actor, org] entry in
            detail.accept(entry, actorID: actor, organizationID: org, waiting: box.waitingRecords)
        }
        defer { delivery.cancel() }
        let combined = try XCTUnwrap(box.enqueue(.edit(.init(jobId: made.id, title: "Upstairs", notes: "")), policyVersion: 1))
        XCTAssertEqual(combined.id, made.id)
        XCTAssertEqual(box.entries.count, 1)
        XCTAssertEqual(detail.shown(in: box)?.title, "Upstairs")
        XCTAssertNil(detail.shown(in: box)?.notes)

        await box.drain(api: api([answer(outcome(combined, id: serverJob))], for: box), useCommandEndpoint: true)
        XCTAssertTrue(box.entries.isEmpty)
        XCTAssertEqual(detail.shown(in: box)?.title, "Upstairs")
        XCTAssertNil(detail.shown(in: box)?.notes)
        let edit = try XCTUnwrap(box.enqueue(.edit(.init(jobId: made.id, title: "Downstairs", notes: "Call first")), policyVersion: 1))
        XCTAssertEqual(edit.jobID, serverJob)
        XCTAssertEqual(detail.shown(in: box)?.title, "Downstairs")
        await box.drain(api: api([answer(outcome(edit))], for: box), useCommandEndpoint: true)
        XCTAssertTrue(box.entries.isEmpty)
        XCTAssertEqual(detail.confirmed?.title, "Downstairs")
        XCTAssertEqual(detail.confirmed?.notes, "Call first")
        XCTAssertEqual(detail.confirmed?.id, made.id)
    }

    func testChangesToARecordThatStillWaitsGoWithIt() throws {
        let box = outbox()
        let made = try XCTUnwrap(box.enqueue(newCustomer(), policyVersion: 1))
        let job = try XCTUnwrap(box.enqueue(newJob(for: made.id), policyVersion: 1))
        box.enqueue(.customerEdit(.init(customerId: made.id, update: EditCustomerUpdate(phone: .clear))), policyVersion: 1)
        box.enqueue(.edit(.init(jobId: job.id, title: "No cooling upstairs", notes: "")), policyVersion: 1)

        XCTAssertEqual(box.entries.map(\.summary), ["New customer Daniele Marlowe", "New job No cooling upstairs"])
        guard case .newCustomer(let customer) = box.entries[0].action, case .newJob(let waiting) = box.entries[1].action else { return XCTFail("changed kind") }
        XCTAssertNil(customer.phone)
        XCTAssertNil(waiting.notes)
        XCTAssertEqual(outbox().entries, box.entries, "On disk before it is ever sent")
    }

    func testANewerTimeReplacesTheOneStillWaitingAndKeepsWhatTheServerHad() async throws {
        let box = outbox()
        let first = FieldScheduleRequest(scheduledFor: "2026-12-28T17:00:00.000Z", timeZone: "America/Los_Angeles", expectedPrior: .at("2026-12-27T17:00:00.000Z"))
        let second = FieldScheduleRequest(scheduledFor: "2026-12-29T17:00:00.000Z", timeZone: "America/Los_Angeles", expectedPrior: .at("2026-12-28T17:00:00.000Z"))
        box.enqueue(.schedule(SchedulePayload(jobId: otherJob, request: first)), policyVersion: 1)
        box.enqueue(.schedule(SchedulePayload(jobId: otherJob, request: second)), policyVersion: 1)
        box.enqueue(.assign(AssignPayload(jobId: otherJob, userId: "u2", expected: .user("u1"))), policyVersion: 1, label: "Mike Reyes")
        XCTAssertEqual(box.entries.count, 2)
        XCTAssertEqual(box.entries[1].summary, "Tech: Mike Reyes")
        XCTAssertTrue(box.holdsVisit(of: otherJob))

        let answers = [URLProtocolFixture.Reply(200, job(otherJob, customer: serverCustomer, scheduledFor: "2026-12-29T17:00:00.000Z")), answer(outcome(box.entries[1]))]
        await box.drain(api: api(answers, for: box), useCommandEndpoint: true)

        XCTAssertTrue(box.entries.isEmpty)
        XCTAssertEqual(calls, ["POST /v1/jobs/\(otherJob)/schedule", "POST /v1/commands"])
        XCTAssertEqual(try body(0)["scheduledFor"] as? String, "2026-12-29T17:00:00.000Z")
        XCTAssertEqual(try body(0)["expectedPriorScheduledFor"] as? String, "2026-12-27T17:00:00.000Z", "The office only ever saw the first time")
        XCTAssertEqual(try commands(1).first?["payload"] as? [String: String], ["jobId": otherJob, "userId": "u2", "expectedAssigneeId": "u1"])
    }

    func testAnEditOfASavedCustomerSaysWhatThisPhoneShowed() async throws {
        let box = outbox()
        let update = EditCustomerUpdate(email: .value("d@marlowe.example"), phone: .clear)
        let expected = CustomerEditExpectation(email: .some(nil), phone: "916-555-0177")
        let edit = try XCTUnwrap(box.enqueue(.customerEdit(.init(customerId: serverCustomer, update: update, expected: expected)), policyVersion: 1))
        XCTAssertEqual(outbox().entries, [edit], "Read back from disk as it was")

        await box.drain(api: api([answer(outcome(edit))], for: box), useCommandEndpoint: true)

        let sent = try XCTUnwrap(try commands(0).first)
        XCTAssertEqual(sent["command"] as? String, "customers.update")
        XCTAssertEqual(sent["payload"] as? NSDictionary, ["customerId": serverCustomer, "email": "d@marlowe.example", "phone": NSNull(),
                                                          "expected": ["email": NSNull(), "phone": "916-555-0177"] as [String: Any]] as NSDictionary)
    }

    // MARK: Files

    func testPhotosOfANewJobWaitForItAndGoToTheIdTheServerGaveIt() async throws {
        let box = outbox(), media = PendingMediaStore(directory: directory.appendingPathComponent("media"))
        media.bind(.init(actorID: actor, organizationID: org, origin: "https://app.thorbis.com"))
        box.follow(media) {}
        let job = try XCTUnwrap(box.enqueue(newJob(for: serverCustomer), policyVersion: 1))
        let photo = PendingMedia(id: UUID().uuidString, jobID: job.id, filename: "work", tags: ["Before"],
                                 capturedAt: Date(timeIntervalSince1970: 1_700_000_000), kind: "photo", mime: "image/jpeg")
        try media.save(photo, data: Data("hello".utf8), context: try XCTUnwrap(media.captureContext))
        func asset(_ state: String) -> String {
            #"{"id":"22222222-2222-4222-8222-222222222222","organizationId":"\#(org)","jobId":"\#(serverJob)","uploaderUserId":"\#(actor)","kind":"photo","mime":"image/jpeg","sizeBytes":5,"originalFilename":"work","contentHash":"2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824","storageKey":"k","uploadState":"\#(state)","tags":[],"archived":false,"createdAt":"2026-10-26T00:00:00Z","updatedAt":"2026-10-26T00:00:00Z"}"#
        }
        let registered = #"{"asset":\#(asset("pending")),"uploadTarget":{"url":"https://storage.example/upload","method":"PUT","expiresAt":"2030-12-31T00:00:00Z","headers":{}}}"#
        let network = URLProtocolFixture.session([.init(201, self.job(serverJob, customer: serverCustomer)), .init(201, registered), .init(200, "{}"), .init(200, asset("stored"))])
        let api = APIClient(session: network, baseURL: "https://app.thorbis.com")
        api.waiting = box.waitingRecords
        box.onWaitingRecords = { [weak api] in api?.waiting = $0 }

        await box.drain(after: media, api: api, useCommandEndpoint: false, canUpload: { true }, storageSession: network)

        XCTAssertTrue(box.entries.isEmpty)
        XCTAssertTrue(media.items.isEmpty)
        XCTAssertEqual(calls.prefix(2), ["POST /v1/jobs", "POST /v1/jobs/\(serverJob)/media"], "The photo went after its job, in the same sync")
        XCTAssertEqual(box.lastSyncSent, 1)
    }

    func testFilesOfADiscardedJobGoWithIt() throws {
        let box = outbox(), media = PendingMediaStore(directory: directory.appendingPathComponent("media"))
        media.bind(.init(actorID: actor, organizationID: org, origin: "https://app.thorbis.com"))
        box.follow(media) {}
        let job = try XCTUnwrap(box.enqueue(newJob(for: serverCustomer), policyVersion: 1))
        for id in [job.id, otherJob] {
            try media.save(PendingMedia(id: UUID().uuidString, jobID: id, filename: "work", tags: [], capturedAt: Date(), kind: "photo", mime: "image/jpeg"),
                           data: Data("hello".utf8), context: try XCTUnwrap(media.captureContext))
        }
        box.dismiss(job)
        XCTAssertEqual(media.items.map(\.jobID), [otherJob])
    }
}
