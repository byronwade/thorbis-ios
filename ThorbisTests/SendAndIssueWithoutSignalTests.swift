import XCTest
@testable import Thorbis

/// An estimate sent and an invoice issued without signal: they wait here as on their way, never as
/// done, go for exactly the paper this person read, and a repeat never sends or issues twice.
@MainActor
final class SendAndIssueWithoutSignalTests: XCTestCase {
    private let actor = "019f0000-0000-7000-8000-000000000011"
    private let org = "019f0000-0000-7000-8000-000000000001"
    private let customer = "019f0000-0000-7000-8000-0000000000c1"
    private let jobID = "019f0000-0000-7000-8000-0000000000d1"
    private let estimateID = "019f0000-0000-7000-8000-00000000e001"
    private let invoiceID = "019f0000-0000-7000-8000-00000000a001"
    private let readAt = "2026-12-26T09:00:00.000Z"
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("send-without-signal-\(UUID().uuidString)")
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

    private func estimate(_ status: String = "draft", revision: Int? = nil, updatedAt: String? = nil) -> String {
        #"""
        {"id":"\#(estimateID)","organizationId":"\#(org)","customerId":"\#(customer)","createdByUserId":"\#(actor)","status":"\#(status)",
        \#(revision.map { #""currentRevisionNumber":\#($0),"# } ?? "")"title":"Compressor replacement",
        "lines":[{"id":"l1","description":"Compressor","quantity":1,"unitPrice":{"amount":97000,"currency":"USD"}}],
        "createdAt":"2026-12-26T08:00:00.000Z","updatedAt":"\#(updatedAt ?? readAt)"}
        """#
    }
    private func draft(_ updatedAt: String? = nil) throws -> EstimateRecord {
        try JSONDecoder().decode(EstimateRecord.self, from: Data(estimate(updatedAt: updatedAt).utf8))
    }
    private func invoice(_ status: String = "draft", linesRevision: Int = 3) -> String {
        #"""
        {"id":"\#(invoiceID)","organizationId":"\#(org)","customerId":"\#(customer)","jobId":"\#(jobID)","createdByUserId":"\#(actor)","origin":"job_completion",
        "sourceOperationKey":"completion:test","status":"\#(status)","lines":[{"id":"l1","description":"Service visit","quantity":1,
        "unitPrice":{"amount":10000,"currency":"USD"}}],"linesRevision":\#(linesRevision),"amountPaid":0,"currency":"USD",
        \#(status == "draft" ? "" : #""issuedAt":"2026-12-26T10:00:00.000Z","#)"createdAt":"2026-12-26T08:00:00.000Z","updatedAt":"\#(readAt)"}
        """#
    }
    private func send(_ draft: EstimateRecord, isOnlyHere: Bool = false, job: String? = nil) -> OutboxEntry.Action {
        .sendEstimate(SendEstimatePayload(draft, jobID: job, isOnlyHere: isOnlyHere))
    }
    private var issue: OutboxEntry.Action {
        .issueInvoice(IssueInvoicePayload(invoiceId: invoiceID, jobId: jobID, customerId: customer, expectedLinesRevision: 3))
    }
    private var cash: OutboxEntry.Action {
        .payment(.init(invoiceId: invoiceID, jobId: jobID, amountCents: 10_000, method: "cash", idempotencyKey: "one-payment"))
    }
    private var calls: [String] { URLProtocolFixture.recorded.map { "\($0.method ?? "") \($0.url?.path ?? "")" } }
    private func body(_ index: Int) throws -> [String: Any] {
        let data = try XCTUnwrap(URLProtocolFixture.recorded[index].body)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: Sending an estimate

    func testASendWithoutSignalWaitsAndIsShownAsOnItsWay() async throws {
        let box = outbox(), draft = try draft()
        let sent: EstimateRecord? = try await box.sendOrKeep(send(draft), policyVersion: 3, offline: true, isCurrent: { true }) {
            XCTFail("There is no signal"); return draft
        }
        XCTAssertNil(sent, "Nothing says it was sent")
        XCTAssertEqual(box.entries.map(\.summary), ["Send estimate Compressor replacement"])
        XCTAssertTrue(box.waitingRecords.isGoing(estimateID))
        XCTAssertEqual(box.waitingRecords.note(for: estimateID), "Waiting to go to your customer")
        XCTAssertEqual(box.waitingRecords.mark(for: estimateID), "Waiting to send")
        XCTAssertEqual(box.waitingRecords.parts(of: customer), [estimateID])
        XCTAssertEqual(outbox().entries, box.entries, "It is still here after a restart")
    }

    func testTheSendNamesTheDraftThisPersonRead() async throws {
        let box = outbox()
        let entry = try XCTUnwrap(box.enqueue(send(try draft()), policyVersion: 3))

        await box.drain(api: api([.init(200, #"{"outcomes":[{"commandId":"\#(entry.id)","status":"applied","result":\#(estimate("sent", revision: 1))}]}"#)], for: box),
                        useCommandEndpoint: true)

        XCTAssertTrue(box.entries.isEmpty)
        XCTAssertFalse(box.waitingRecords.isGoing(estimateID))
        let command = try XCTUnwrap((body(0)["commands"] as? [[String: Any]])?.first)
        XCTAssertEqual(command["command"] as? String, "estimates.send")
        let payload = try XCTUnwrap(command["payload"] as? [String: Any])
        XCTAssertEqual(Set(payload.keys), ["estimateId", "expectedRevisionNumber", "expectedUpdatedAt"])
        XCTAssertEqual(payload["expectedRevisionNumber"] as? Int, 0)
        XCTAssertEqual(payload["expectedUpdatedAt"] as? String, readAt)
    }

    func testAnEstimateMadeHereIsSentOnceItIsMadeUnderTheIdItGets() async throws {
        let box = outbox()
        let request = FieldEstimateCreate(customerId: customer, title: "Compressor replacement", lines: [
            FieldEstimateLineInput(description: "Compressor", quantity: 1, unitPrice: .init(amount: 97_000, currency: "USD"), source: .manual),
        ], jobId: jobID)
        let kept = try XCTUnwrap(box.keepEstimate(request, key: TimeOrderedUUID.string(), policyVersion: 3, since: nil))
        box.enqueue(send(kept, isOnlyHere: true, job: jobID), policyVersion: 3)
        XCTAssertEqual(box.waitingRecords.note(for: kept.id), "Waiting to send")

        await box.drain(api: api([.init(201, estimate()), .init(200, estimate("sent", revision: 1))], for: box), useCommandEndpoint: false)

        XCTAssertTrue(box.entries.isEmpty)
        XCTAssertEqual(calls, ["POST /v1/estimates", "POST /v1/estimates/\(estimateID)/send"])
        XCTAssertEqual(try body(1).keys.sorted(), ["expectedRevisionNumber"], "The time it was made here means nothing to the server")
    }

    func testARefusedEstimateKeepsItsSend() async throws {
        let box = outbox()
        let request = FieldEstimateCreate(customerId: customer, title: "Compressor replacement", lines: [])
        let kept = try XCTUnwrap(box.keepEstimate(request, key: TimeOrderedUUID.string(), policyVersion: 3, since: nil))
        box.enqueue(send(kept, isOnlyHere: true), policyVersion: 3)

        await box.drain(api: api([.init(422, #"{"title":"validation","status":422}"#)], for: box), useCommandEndpoint: false)

        XCTAssertEqual(box.entries.map(\.isRefused), [true, false])
        XCTAssertEqual(box.entries.last?.state, .held)
        XCTAssertEqual(box.entries.inFront(of: box.entries[1])?.id, kept.id)
        XCTAssertEqual(calls.count, 1)
    }

    func testADraftSomeoneChangedIsNotSentAndPressingAgainSendsTheOneReadNow() async throws {
        let box = outbox()
        box.enqueue(send(try draft()), policyVersion: 3)
        let changed = "2026-12-26T09:30:00.000Z"

        await box.drain(api: api([
            .init(409, #"{"title":"conflict","status":409,"code":"stale_draft","detail":"estimate draft changed since it was read; reload it before sending"}"#),
            .init(200, estimate(updatedAt: changed)),
        ], for: box), useCommandEndpoint: false)

        XCTAssertEqual(box.entries.first?.state, .rejected("Someone else changed this estimate. Please review the current estimate, then try again."))
        XCTAssertFalse(box.waitingRecords.isGoing(estimateID), "The screen offers Send again")
        XCTAssertEqual(box.waitingRecords.note(for: estimateID), WaitingRecords.reviewWords)

        box.enqueue(send(try draft(changed)), policyVersion: 3)
        XCTAssertEqual(box.entries.count, 1)
        XCTAssertEqual(box.entries.first?.state, .pending)
        guard case .sendEstimate(let payload)? = box.entries.first?.action else { return XCTFail("Not kept") }
        XCTAssertEqual(payload.expectedUpdatedAt, changed)
    }

    func testASendThatHadArrivedAndWasAnsweredIsDone() async throws {
        let box = outbox()
        box.enqueue(send(try draft()), policyVersion: 3)

        await box.drain(api: api([
            .init(409, #"{"title":"conflict","status":409,"detail":"cannot send estimate in status approved"}"#),
            .init(200, estimate("approved", revision: 1)),
        ], for: box), useCommandEndpoint: false)

        XCTAssertTrue(box.entries.isEmpty)
    }

    // MARK: Issuing an invoice

    func testCashWaitsBehindTheIssueAndGoesAfterIt() async throws {
        let box = outbox()
        box.enqueue(issue, policyVersion: 3, label: "INV-00A001")
        box.enqueue(issue, policyVersion: 3, label: "INV-00A001")
        XCTAssertEqual(box.entries.map(\.summary), ["Issue INV-00A001"], "Pressed twice is issued once")
        XCTAssertNil(box.entries.first?.command, "There is no offline command for it")
        XCTAssertTrue(box.waitsToIssue(invoiceID: invoiceID))
        XCTAssertEqual(box.waitingRecords.note(for: invoiceID), "Waiting to be issued")
        box.enqueue(cash, policyVersion: 3)

        let receipt = #"{"id":"019f0000-0000-7000-8000-00000000b001","organizationId":"\#(org)","invoiceId":"\#(invoiceID)","amount":{"amount":10000,"currency":"USD"},"method":"cash","status":"recorded","collectionEvidence":{"purpose":"physical_service","source":{"kind":"job","id":"\#(jobID)"}},"idempotencyKey":"one-payment","recordedAt":"2026-12-26T12:30:00Z"}"#
        await box.drain(api: api([.init(200, invoice("issued")), .init(201, receipt)], for: box), useCommandEndpoint: true)

        XCTAssertTrue(box.entries.isEmpty)
        XCTAssertEqual(calls, ["POST /v1/invoices/\(invoiceID)/issue", "POST /v1/invoices/\(invoiceID)/payments"])
        XCTAssertEqual(try body(0)["expectedLinesRevision"] as? Int, 3)
    }

    func testCashCanBeTakenOnceTheIssueWaitsAndNotBefore() async throws {
        let box = outbox()
        let client = api([URLProtocolFixture.offline], for: box)
        let model = InvoicePaymentCollectionModel(api: client, invoiceID: invoiceID,
                                                  intentStore: InvoicePaymentIntentStore(defaults: UserDefaults(suiteName: "intents.\(UUID().uuidString)")!))
        model.outbox = box
        XCTAssertTrue(model.acceptInvoiceMutationResponse(try JSONDecoder().decode(InvoiceRecord.self, from: Data(invoice().utf8))))
        await model.load()
        XCTAssertTrue(model.offlineCopy)
        XCTAssertFalse(model.canRecordPayment, "A draft takes no money")

        box.enqueue(issue, policyVersion: 3)
        XCTAssertTrue(model.canRecordPayment)
        let taken = await model.record(amountCents: 10_000, method: .cash)
        XCTAssertTrue(taken)
        XCTAssertEqual(box.entries.map(\.jobID), [jobID, jobID], "The cash goes right behind the issue")
        XCTAssertEqual(model.collectableCents, 0)
        XCTAssertFalse(model.canOfferCollection)
    }

    func testAnInvoiceSomeoneChangedIsNotIssuedAndTheCashWaitsForThePerson() async throws {
        let box = outbox()
        box.enqueue(issue, policyVersion: 3, label: "INV-00A001")
        box.enqueue(cash, policyVersion: 3)

        await box.drain(api: api([
            .init(409, #"{"title":"conflict","status":409,"detail":"This invoice changed after you opened it. Look at it again, then issue it."}"#),
            .init(200, invoice(linesRevision: 4)),
        ], for: box), useCommandEndpoint: false)

        XCTAssertEqual(box.entries.first?.state, .rejected("This invoice changed after you opened it. Look at it again, then issue it."))
        XCTAssertEqual(box.entries.last?.state, .held)
        XCTAssertFalse(box.waitsToIssue(invoiceID: invoiceID), "Nothing more is taken for it until the person looks")
        XCTAssertEqual(box.waitingPayments(invoiceID: invoiceID).map(\.amountCents), [10_000], "The money in hand still counts")
    }

    func testAnIssueThatHadArrivedIsDone() async throws {
        let box = outbox()
        box.enqueue(issue, policyVersion: 3)
        await box.drain(api: api([.init(409, #"{"title":"conflict","status":409,"detail":"changed"}"#), .init(200, invoice("paid"))], for: box),
                        useCommandEndpoint: false)
        XCTAssertTrue(box.entries.isEmpty)
    }
}
