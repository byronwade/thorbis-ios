import XCTest
@testable import Thorbis

/// Changes to a customer without signal: what can wait on this phone waits, and what can't says so.
@MainActor
final class ChangesWithoutSignalTests: XCTestCase {
    private let actor = "019f0000-0000-7000-8000-000000000011"
    private let org = "019f0000-0000-7000-8000-000000000001"
    private let customerID = "019f0000-0000-7000-8000-0000000000c1"
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("changes-\(UUID().uuidString)")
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
    private func api(_ replies: [URLProtocolFixture.Reply]) -> APIClient {
        APIClient(session: URLProtocolFixture.session(replies), baseURL: "https://app.thorbis.com")
    }
    private func customer(name: String = "Marlowe", phone: String = "916-555-0177") -> String {
        #"{"id":"\#(customerID)","organizationId":"\#(org)","name":"\#(name)","phone":"\#(phone)","address":"412 Birchwood Ln","archived":false,"createdAt":"2026-12-20T12:00:00.000Z","updatedAt":"2026-12-26T12:00:00.000Z"}"#
    }
    private var place: String {
        #"{"id":"019f0000-0000-7000-8000-00000000a001","organizationId":"\#(org)","customerId":"\#(customerID)","label":"Home","kind":"service","address":"412 Birchwood Ln","createdAt":"2026-12-20T12:00:00.000Z","updatedAt":"2026-12-20T12:00:00.000Z"}"#
    }
    private var calls: [String] { URLProtocolFixture.recorded.map { "\($0.method ?? "") \($0.url?.path ?? "")" } }

    // MARK: Editing a customer

    private func opened(places: String = "") async -> EditCustomerModel {
        let model = EditCustomerModel(customerID: customerID)
        await model.load(api: api([.init(200, customer()), .init(200, #"{"items":[\#(places)]}"#)]))
        return model
    }

    func testAnEditWaitsWithWhatThePhoneShowedBefore() async throws {
        let box = outbox(), model = await opened()
        model.draft?.name = "Marlowe Rentals"
        model.draft?.phone = ""
        let saved = await model.save(api: api([]), outbox: box, policyVersion: 3, offline: true, isCurrent: { true })

        XCTAssertTrue(calls.isEmpty)
        XCTAssertEqual(saved?.name, "Marlowe Rentals")
        XCTAssertNil(saved?.phone)
        guard case .customerEdit(let edit)? = box.entries.first?.action else { return XCTFail("Not kept") }
        XCTAssertEqual(edit.update, EditCustomerUpdate(name: "Marlowe Rentals", phone: .clear))
        XCTAssertEqual(edit.expected, CustomerEditExpectation(name: "Marlowe", phone: "916-555-0177"))
        XCTAssertEqual(box.waitingRecords.note(for: customerID), "Your changes are waiting to send")
        XCTAssertEqual(model.draft?.hasChanges, false, "Pressing Save again keeps nothing twice")
    }

    func testAnAddressOnItsOwnPlaceNeedsAConnectionAndSaysTheRestIsKept() async {
        let box = outbox(), model = await opened(places: place)
        XCTAssertTrue(model.placeNeedsSignal)
        model.draft?.name = "Marlowe Rentals"
        model.draft?.serviceAddress = "9 Alder Ct"
        let saved = await model.save(api: api([URLProtocolFixture.offline, URLProtocolFixture.offline]), outbox: box, policyVersion: 3, offline: false,
                                     isCurrent: { true })
        XCTAssertNil(saved)
        XCTAssertEqual(box.entries.count, 1)
        XCTAssertEqual(model.saveError, "The other changes are kept on this phone. The address and its notes need a connection. Try again when you have signal.")
    }

    func testACustomerWithNoPlaceKeepsTheirAddressOnTheirRecordWhichCanWait() async {
        let model = await opened()
        XCTAssertFalse(model.placeNeedsSignal)
    }

    func testAnEditThatHadArrivedIsNotCalledRefused() async throws {
        let box = outbox()
        let edit = CustomerEditPayload(customerId: customerID, update: EditCustomerUpdate(name: "Marlowe Rentals"),
                                       expected: CustomerEditExpectation(name: "Marlowe"))
        box.enqueue(.customerEdit(edit), policyVersion: 3)
        let changed = #"{"title":"conflict","status":409,"category":"conflict","detail":"customer changed"}"#
        await box.drain(api: api([.init(409, changed), .init(200, customer(name: "Marlowe Rentals"))]), useCommandEndpoint: false)
        XCTAssertTrue(box.entries.isEmpty)

        box.enqueue(.customerEdit(edit), policyVersion: 3)
        await box.drain(api: api([.init(409, changed), .init(200, customer(name: "Marlowe LLC"))]), useCommandEndpoint: false)
        XCTAssertEqual(box.entries.first?.isRefused, true, "The office wrote something else")
    }

    // MARK: Notes, contacts and properties

    func testANoteIsKeptAndShowsAmongTheOthersUntilItIsSent() async throws {
        let box = outbox(), notes = CustomerServerNotes()
        try await notes.add("Dog in back yard", to: customerID, by: actor, api: api([]), outbox: box, policyVersion: 3, offline: true, isCurrent: { true })
        XCTAssertTrue(calls.isEmpty)
        let kept = try XCTUnwrap(box.waitingRecords.customerNotes.first)
        XCTAssertEqual(kept.body, "Dog in back yard")
        XCTAssertEqual(box.waitingRecords.note(for: kept.id), "Waiting to send")
        XCTAssertEqual(box.waitingRecords.parts(of: customerID), [kept.id])
        XCTAssertFalse(box.waitingRecords.holds(kept.id), "A note is no record a request could name")

        box.markRejectedForTesting(kept.id, reason: "This customer is archived.")
        XCTAssertEqual(box.waitingRecords.note(for: kept.id), WaitingRecords.reviewWords)
    }

    func testANoteWhoseSignalWentOnTheWayIsLookedForBeforeItIsSentAgain() async throws {
        let box = outbox(), notes = CustomerServerNotes()
        // The save goes out, its answer doesn't come back, and neither do the notes read after it.
        try await notes.add("Gate sticks", to: customerID, by: actor, api: api([URLProtocolFixture.offline, URLProtocolFixture.offline]), outbox: box,
                            policyVersion: 3, offline: false, isCurrent: { true })
        XCTAssertEqual(box.entries.first?.attempted, true)
        let landed = #"{"id":"n9","customerId":"\#(customerID)","authorUserId":"\#(actor)","body":"Gate sticks","createdAt":"2099-12-20T17:00:00.000Z"}"#
        await box.drain(api: api([.init(200, #"{"items":[\#(landed)]}"#)]), useCommandEndpoint: false)
        XCTAssertEqual(calls, ["GET /v1/customers/\(customerID)/notes"], "It is there: nothing is written twice")
        XCTAssertTrue(box.entries.isEmpty)
    }

    func testARefusedNoteIsNotKept() async {
        let box = outbox(), notes = CustomerServerNotes()
        do {
            try await notes.add("Gate sticks", to: customerID, by: actor, api: api([.init(403, #"{"title":"Forbidden","status":403}"#)]), outbox: box,
                                policyVersion: 3, offline: false, isCurrent: { true })
            XCTFail("A refusal is said at once")
        } catch {}
        XCTAssertTrue(box.entries.isEmpty)
    }

    func testAContactAddedWithoutSignalShowsInTheirListAndGoesLater() async throws {
        let box = outbox()
        let payload = NewContactPayload(customerId: customerID, contact: FieldContactCreate(name: "Danielle Marlowe", role: "Homeowner", phone: "916-555-0100"))
        let sent: CustomerContactRecord? = try await box.sendOrKeep(.newContact(payload), policyVersion: 3, offline: true, isCurrent: { true }) {
            throw Problem(title: "Nothing is asked without signal", status: nil, detail: nil)
        }
        XCTAssertNil(sent)
        let kept = try XCTUnwrap(box.waitingRecords.contacts.last { payload.matches($0) })
        XCTAssertEqual(box.waitingRecords.note(for: kept.id), "Waiting to send")
        XCTAssertEqual(box.waitingRecords.parts(of: customerID), [kept.id])

        let saved = #"{"id":"019f0000-0000-7000-8000-00000000d001","organizationId":"\#(org)","customerId":"\#(customerID)","name":"Danielle Marlowe","role":"Homeowner","phone":"916-555-0100","primary":true,"createdAt":"2026-12-26T12:00:00.000Z","updatedAt":"2026-12-26T12:00:00.000Z"}"#
        await box.drain(api: api([.init(201, saved)]), useCommandEndpoint: true)
        XCTAssertEqual(calls.last, "POST /v1/customers/\(customerID)/contacts")
        XCTAssertTrue(box.entries.isEmpty)
        XCTAssertTrue(box.waitingRecords.contacts.isEmpty)
    }
}
