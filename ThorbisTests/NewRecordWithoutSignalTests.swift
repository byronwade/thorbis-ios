import XCTest
@testable import Thorbis

/// New customer and Book a job without signal: what was typed waits on this phone, and what an
/// earlier try had already saved is found instead of made again.
@MainActor
final class NewRecordWithoutSignalTests: XCTestCase {
    private let actor = "019f0000-0000-7000-8000-000000000011"
    private let org = "019f0000-0000-7000-8000-000000000001"
    private let allowed = NewCustomerSave.Access(canAdd: true, canCheck: true)
    private let place = "019f0000-0000-7000-8000-00000000a001"
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("without-signal-\(UUID().uuidString)")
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

    private func api(_ replies: [URLProtocolFixture.Reply], for box: FieldOutbox) -> APIClient {
        let api = APIClient(session: URLProtocolFixture.session(replies), baseURL: "https://app.thorbis.com")
        api.waiting = box.waitingRecords
        box.onWaitingRecords = { [weak api] in api?.waiting = $0 }
        return api
    }

    private let request = NewCustomerRequest(name: "Daniele Marlowe", phone: "(916) 555-0177", address: "412 Birchwood Ln", accountType: "residential")
    private let person = FieldContactCreate(name: "Mike Reyes", role: "On site", phone: "(916) 555-0142")

    private func customer(_ id: String, name: String = "Daniele Marlowe", changedAfter: TimeInterval = 0) -> String {
        let now = Date()
        return #"{"id":"\#(id)","organizationId":"\#(org)","name":"\#(name)","phone":"916-555-0177","address":"412 Birchwood Ln","archived":false,"createdAt":"\#(WaitingRecords.stamp(now))","updatedAt":"\#(WaitingRecords.stamp(now.addingTimeInterval(changedAfter)))"}"#
    }
    private func job(_ id: String, customer: String, title: String = "AC not cooling") -> String {
        let now = WaitingRecords.stamp(Date())
        return #"{"id":"\#(id)","organizationId":"\#(org)","customerId":"\#(customer)","title":"\#(title)","notes":"Side gate","status":"scheduled","createdAt":"\#(now)","updatedAt":"\#(now)"}"#
    }
    private var calls: [String] { URLProtocolFixture.recorded.map { "\($0.method ?? "") \($0.url?.path ?? "")" } }

    // MARK: New customer

    func testWithoutSignalTheCustomerTheirAddressAndThePersonWaitInThatOrder() throws {
        let box = outbox(), key = NewRecordKey<NewCustomerRequest>()

        let outcome = try NewCustomerSave.keep(request, referralSource: "Yard sign", gateCode: "4482#", accessNotes: "Dog in the yard", person: person,
                                               key: key.value, since: nil, outbox: box, policyVersion: 3, access: allowed)

        XCTAssertTrue(outcome.waits)
        XCTAssertNil(outcome.owed)
        XCTAssertEqual(outcome.customer.id, key.value)
        XCTAssertEqual(outcome.customer.name, "Daniele Marlowe")
        XCTAssertEqual(outcome.customer.phone, "(916) 555-0177", "The next caller with this number is recognized without signal")
        XCTAssertEqual(box.entries.count, 3)
        guard case .newCustomer(let made) = box.entries[0].action, case .newProperty(let home) = box.entries[1].action,
              case .newContact(let contact) = box.entries[2].action else { return XCTFail("Not in order") }
        XCTAssertEqual(made.referralSource, "Yard sign")
        XCTAssertEqual(home.customerId, key.value)
        XCTAssertEqual(home.location.label, "Home")
        XCTAssertEqual(home.location.gateCode, "4482#")
        XCTAssertEqual(home.location.notes, "Dog in the yard")
        XCTAssertEqual(contact.customerId, key.value)
        XCTAssertEqual(box.entries.map(\.attempted), [nil, nil, nil], "Nothing was tried, so nothing is looked for")
        XCTAssertNotNil(box.waitingRecords.note(for: key.value))
    }

    func testARoleThatCantAddPropertiesIsToldWhileTheCustomerWaits() throws {
        let box = outbox()
        let outcome = try NewCustomerSave.keep(request, person: person, key: NewRecordKey<String>().value, since: nil, outbox: box, policyVersion: 3,
                                               access: NewCustomerSave.Access(canAdd: false, canCheck: true))
        XCTAssertEqual(box.entries.count, 1)
        XCTAssertEqual(outcome.owed?.reason, .refused)
    }

    func testAPropertyWhoseTryLostItsSignalGoesByItself() async throws {
        let box = outbox()
        let made = customer(place)
        let run = { (last: URLProtocolFixture.Reply) async throws -> NewCustomerSave.Outcome in
            try await NewCustomerSave.run(self.request, api: self.api([.init(201, made), last], for: box), access: self.allowed, currentAuthority: { true })
        }
        let lost = NewCustomerSave.keepingOwed(try await run(URLProtocolFixture.timedOut), outbox: box, policyVersion: 3)
        XCTAssertNil(lost.owed, "Nothing is left for the person to try again")
        XCTAssertFalse(lost.waits, "The customer is saved")
        XCTAssertEqual(box.entries.count, 1)
        XCTAssertEqual(box.entries.first?.attempted, true, "It may have arrived, so it is looked for first")

        let failed = NewCustomerSave.keepingOwed(try await run(.init(500)), outbox: box, policyVersion: 3)
        XCTAssertNotNil(failed.owed, "The server answered, so the person decides")
        XCTAssertEqual(box.entries.count, 1)
    }

    func testThePersonWaitsOnlyWhenTheSignalWasLost() async {
        let box = outbox()
        let saved = Customer(id: place, name: "Daniele Marlowe", archived: false, createdAt: nil)
        var keptSince: Date?
        let lost = await NewCustomerSave.addPerson(person, to: saved, api: api([URLProtocolFixture.offline], for: box), access: allowed) { keptSince = $0; return true }
        XCTAssertNil(lost)
        XCTAssertNotNil(keptSince)

        keptSince = nil
        let refused = await NewCustomerSave.addPerson(person, to: saved, api: api([.init(400)], for: box), access: allowed) { keptSince = $0; return true }
        XCTAssertNotNil(refused)
        XCTAssertNil(keptSince)
    }

    func testAKeyKnowsSinceWhenItsRecordMayBeSaved() {
        var key = NewRecordKey<String>()
        let start = Date(timeIntervalSince1970: 1_798_000_000)
        XCTAssertNil(key.mayBeSavedSince)
        key.sending("a", now: start)
        key.failed(with: Problem(title: "Timeout", status: 504, detail: nil))
        key.sending("b", now: start.addingTimeInterval(60))
        XCTAssertEqual(key.mayBeSavedSince, start, "The first try may be the one that was saved")
        key.failed(with: Problem(title: "Validation", status: 400, detail: nil))
        XCTAssertEqual(key.mayBeSavedSince, start)

        var refused = NewRecordKey<String>()
        refused.sending("a", now: start)
        refused.failed(with: Problem(title: "Validation", status: 400, detail: nil))
        XCTAssertNil(refused.mayBeSavedSince, "A refused try made nothing")
    }

    // MARK: What an earlier try had saved

    func testWhatChangedAfterATryThatWasSavedGoesAsAnEditOfThatRecord() async throws {
        let box = outbox(), key = NewRecordKey<String>().value
        _ = box.keepCustomer(NewCustomerPayload(request), key: key, policyVersion: 3, since: Date())
        let waiting = try XCTUnwrap(box.keepJob(FieldJobCreate(customerId: key, title: "AC not cooling", locationId: nil, notes: "Side gate"),
                                               key: NewRecordKey<String>().value, policyVersion: 3, since: Date()))

        await box.drain(api: api([
            .init(200, customer(key, name: "Daniel Marlow")),
            .init(200, customer(key)),
            .init(200, job(waiting.id, customer: key, title: "AC not coolng")),
            .init(200, job(waiting.id, customer: key)),
        ], for: box), useCommandEndpoint: false)

        XCTAssertTrue(box.entries.isEmpty)
        XCTAssertEqual(calls, ["GET /v1/customers/\(key)", "POST /v1/customers/\(key)", "GET /v1/jobs/\(waiting.id)", "POST /v1/jobs/\(waiting.id)"])
        let body = try XCTUnwrap(URLProtocolFixture.recorded[1].body)
        XCTAssertEqual(try JSONSerialization.jsonObject(with: body) as? [String: String], ["name": "Daniele Marlowe"], "Only what changed")
        let words = try XCTUnwrap(URLProtocolFixture.recorded[3].body)
        XCTAssertEqual(try JSONSerialization.jsonObject(with: words) as? [String: String], ["title": "AC not cooling"])
    }

    func testARecordTheOfficeChangedSinceIsLeftAlone() async throws {
        let box = outbox(), key = NewRecordKey<String>().value
        _ = box.keepCustomer(NewCustomerPayload(request), key: key, policyVersion: 3, since: Date())
        await box.drain(api: api([.init(200, customer(key, name: "Daniele M. Marlowe", changedAfter: 40))], for: box), useCommandEndpoint: false)
        XCTAssertTrue(box.entries.isEmpty)
        XCTAssertEqual(calls, ["GET /v1/customers/\(key)"])
    }

    func testAJobSavedForAnotherCustomerIsLeftToThePerson() async throws {
        let box = outbox()
        let waiting = try XCTUnwrap(box.keepJob(FieldJobCreate(customerId: place, title: "AC not cooling"), key: NewRecordKey<String>().value,
                                               policyVersion: 3, since: Date()))
        XCTAssertEqual(waiting.customerId, place)
        await box.drain(api: api([.init(200, job(waiting.id, customer: "019f0000-0000-7000-8000-00000000c002"))], for: box), useCommandEndpoint: false)
        guard case .rejected(let words)? = box.entries.first?.state else { return XCTFail("Not refused") }
        XCTAssertEqual(words, FieldOutbox.otherCustomerWords)
    }

    // MARK: A new time or tech

    private func time(_ value: String?, was: FieldExpectedSchedule = .unscheduled) -> OutboxEntry.Action {
        .schedule(SchedulePayload(jobId: place, request: FieldScheduleRequest(scheduledFor: value, expectedPrior: was)))
    }

    func testAChangeIsSentWithSignalAndKeptWithoutIt() async throws {
        let box = outbox()
        let answer = try await box.sendOrKeep(time("2026-12-28T17:00:00.000Z"), policyVersion: 3, offline: false, isCurrent: { true }) { "saved" }
        XCTAssertEqual(answer, "saved")
        XCTAssertTrue(box.entries.isEmpty)

        let kept = try await box.sendOrKeep(time("2026-12-28T17:00:00.000Z"), policyVersion: 3, offline: true, isCurrent: { true }) { () -> String in
            XCTFail("Nothing is sent without signal"); return ""
        }
        XCTAssertNil(kept)
        XCTAssertEqual(box.entries.count, 1)
        XCTAssertEqual(box.waitingRecords.note(for: place), "The new time is waiting to send")

        // With signal again, but the first one is still here: this one goes behind it, not past it.
        let behind = try await box.sendOrKeep(.note(.init(jobId: place, body: "Side gate")), policyVersion: 3, offline: false, isCurrent: { true }) { "sent" }
        XCTAssertNil(behind)
        XCTAssertEqual(box.entries.count, 2)
    }

    func testAChangeWhoseSignalWentIsKeptAndARefusedOneIsNot() async throws {
        let box = outbox()
        let dropped = Problem(title: "Network error", status: nil, detail: nil, transportFailure: true)
        let kept = try await box.sendOrKeep(time(nil), policyVersion: 3, offline: false, isCurrent: { true }) { () -> String in throw dropped }
        XCTAssertNil(kept)
        XCTAssertEqual(box.entries.count, 1)
        box.clearAll()

        // The server's no is said on the screen, and nobody else's change is kept for the next person.
        for (problem, current) in [(Problem(title: "Conflict", status: 409, detail: "Moved."), true), (dropped, false)] {
            do {
                _ = try await box.sendOrKeep(time(nil), policyVersion: 3, offline: false, isCurrent: { current }) { () -> String in throw problem }
                XCTFail("Said nothing")
            } catch {
                XCTAssertEqual((error as? Problem)?.status, problem.status)
            }
            XCTAssertTrue(box.entries.isEmpty)
        }
    }

    func testASyncThatLosesTheSignalSaysSoUntilTheNextOne() async throws {
        let box = outbox()
        box.enqueue(time(nil), policyVersion: 3)
        await box.drain(api: api([URLProtocolFixture.offline], for: box), useCommandEndpoint: true)
        XCTAssertNotNil(box.stoppedAt)
        XCTAssertEqual(box.entries.count, 1)

        await box.drain(api: api([.init(200, job(place, customer: "c"))], for: box), useCommandEndpoint: true)
        XCTAssertNil(box.stoppedAt)
        XCTAssertTrue(box.entries.isEmpty)
    }

    // MARK: What the forms read without signal

    func testACallerIsFoundByNumberAmongTheSavedCustomers() throws {
        let saved = try JSONDecoder().decode([Customer].self, from: Data(#"""
        [{"id":"a","name":"Old","archived":true,"phone":"916-555-0177"},{"id":"b","name":"Daniele Marlowe","phone":"+1 916 555 0177"},{"id":"c","name":"No number"}]
        """#.utf8))
        XCTAssertEqual(CustomerPhoneLookup.saved("(916) 555-0177", in: saved)?.id, "b")
        XCTAssertNil(CustomerPhoneLookup.saved("555-0177", in: saved), "Part of a number is not that number")
        XCTAssertNil(CustomerPhoneLookup.saved("", in: saved))
    }

    func testTheTeamListIsKeptOnThePhone() {
        XCTAssertTrue(SavedCopies.isKept("/v1/organization/assignees"))
    }
}
