import Foundation
import XCTest
@testable import Thorbis

/// Voiding an invoice: when it is offered, what is sent, and the server's own refusals.
@MainActor
final class InvoiceVoidingTests: XCTestCase {
    private let id = "019f0000-0000-7000-8000-0000000000a1"

    // MARK: Offer

    func testVoidIsOfferedOnlyToSomeoneWhoMayAndOnlyOnAServerThatCan() throws {
        let issued = try invoice("issued")
        XCTAssertEqual(offer(issued), .ready)
        XCTAssertEqual(offer(issued, allowed: false), .hidden)
        XCTAssertEqual(offer(issued, serverCan: false), .hidden,
                       "The server that is live today has the permission and no way to void")
    }

    func testVoidSaysWhatStandsInTheWay() throws {
        XCTAssertEqual(offer(try invoice("issued", paid: 5_000)),
                       .blocked("Refund the payments first"))
        XCTAssertEqual(offer(try invoice("issued"), offline: true), .blocked("Needs a connection"))
        XCTAssertEqual(offer(try invoice("draft")), .ready)
        XCTAssertEqual(offer(try invoice("void")), .hidden)
    }

    func testABillFromAScheduleIsPutRightOnTheSchedule() throws {
        XCTAssertEqual(offer(try invoice("issued", scheduleID: "s")), .hidden)
        XCTAssertEqual(offer(try invoice("draft", scheduleID: "s")), .ready)
    }

    /// Cash in hand and not on the invoice yet: after a void the server refuses it, and the money is on no invoice.
    func testAPaymentNotRecordedYetHoldsTheVoidBack() throws {
        XCTAssertEqual(offer(try invoice("issued"), paymentWaiting: true), .blocked("A payment is waiting to record"))
        XCTAssertEqual(offer(try invoice("issued"), offline: true, paymentWaiting: true), .blocked("A payment is waiting to record"))
        XCTAssertEqual(offer(try invoice("issued", paid: 5_000), paymentWaiting: true), .blocked("Refund the payments first"))
        XCTAssertEqual(offer(try invoice("void"), paymentWaiting: true), .hidden)
        XCTAssertEqual(offer(try invoice("issued"), allowed: false, paymentWaiting: true), .hidden)
    }

    func testCashTakenOnThisPhoneCountsUntilTheInvoiceShowsIt() async throws {
        let box = try outbox()
        let model = InvoicePaymentCollectionModel(api: APIClient(session: URLProtocolFixture.session([]), baseURL: "https://app.thorbis.com"),
                                                  invoiceID: id, intentStore: InvoicePaymentIntentStore(defaults: try defaults()))
        model.outbox = box
        XCTAssertFalse(model.holdsUnrecordedPayment)

        // Another invoice's cash is no reason to hold this one.
        XCTAssertNotNil(box.enqueue(.payment(.init(invoiceId: "019f0000-0000-7000-8000-0000000000a2", jobId: nil, amountCents: 1_000,
                                                   method: "cash", idempotencyKey: "other")), policyVersion: 1))
        XCTAssertFalse(model.holdsUnrecordedPayment)

        let cash = try XCTUnwrap(box.enqueue(.payment(.init(invoiceId: id, jobId: nil, amountCents: 40_000, method: "cash",
                                                            idempotencyKey: "cash-1")), policyVersion: 1))
        XCTAssertTrue(model.holdsUnrecordedPayment)

        // The server refused it: it waits in Review, and the cash is still in hand.
        await box.drain(api: APIClient(session: URLProtocolFixture.session([
            .init(422, #"{"title":"Unprocessable","status":422,"detail":"Not now."}"#),
            .init(422, #"{"title":"Unprocessable","status":422,"detail":"Not now."}"#),
        ]), baseURL: "https://app.thorbis.com"), useCommandEndpoint: true)
        let refused = try XCTUnwrap(box.entries.first { $0.id == cash.id })
        XCTAssertNotEqual(refused.state, .pending)
        XCTAssertTrue(model.holdsUnrecordedPayment)

        box.dismiss(refused)
        XCTAssertFalse(model.holdsUnrecordedPayment)
    }

    /// The request went out and no answer came: it may or may not be on the invoice.
    func testAPaymentWithoutAnAnswerCountsToo() async throws {
        defer { JobDetailCache.clearAll() }
        let store = InvoicePaymentIntentStore(defaults: try defaults())
        XCTAssertTrue(store.save(FieldRecordPaymentRequest(amount: .init(amount: 40_000, currency: "USD"), method: .cash, idempotencyKey: "cash-1"),
                                 organizationID: "o", invoiceID: id))
        let model = InvoicePaymentCollectionModel(api: APIClient(session: URLProtocolFixture.session([
            .init(200, try json("issued")), .init(200, #"{"items":[]}"#),
        ]), baseURL: "https://app.thorbis.com"), invoiceID: id, intentStore: store)
        await model.load()
        XCTAssertEqual(model.invoice?.amountPaid, 0)
        XCTAssertEqual(model.waitingCents, 0)
        XCTAssertTrue(model.holdsUnrecordedPayment)
    }

    // MARK: Request

    func testTheTrimmedReasonIsPostedAndTheVoidedInvoiceComesBack() async throws {
        let api = APIClient(session: URLProtocolFixture.session([.init(200, try json("void"))]), baseURL: "https://app.thorbis.com")
        let voided = try await api.voidFieldInvoice(id, reason: "  Billed twice \n")
        XCTAssertEqual(voided.status, "void")
        let request = try XCTUnwrap(URLProtocolFixture.recorded.first)
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.url?.path, "/v1/invoices/\(id)/void")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.body)) as? [String: String])
        XCTAssertEqual(body, ["reason": "Billed twice"])
    }

    func testAReasonTheServerWouldRefuseIsNeverSent() async throws {
        let api = APIClient(session: URLProtocolFixture.session([]), baseURL: "https://app.thorbis.com")
        for (reason, words) in [(" ab ", InvoiceVoiding.missingReason), (String(repeating: "a", count: 2_001), InvoiceVoiding.longReason)] {
            do { _ = try await api.voidFieldInvoice(id, reason: reason); XCTFail("sent") }
            catch { XCTAssertEqual(InvoiceVoiding.problem(error), words) }
        }
        XCTAssertTrue(URLProtocolFixture.recorded.isEmpty)
    }

    func testTheServersRefusalIsShownAsItIs() async throws {
        let sentences = [
            "This invoice has $120.00 in payments. Refund them first, then void it.",
            "This invoice belongs to a billing schedule and was already issued, so it cannot be voided. Refund it or adjust the next bill instead.",
        ]
        for sentence in sentences {
            let api = APIClient(session: URLProtocolFixture.session([
                .init(409, #"{"title":"conflict","status":409,"detail":"\#(sentence)","category":"conflict"}"#)
            ]), baseURL: "https://app.thorbis.com")
            do { _ = try await api.voidFieldInvoice(id, reason: "Billed twice"); XCTFail("voided") }
            catch { XCTAssertEqual(InvoiceVoiding.problem(error), sentence) }
        }
    }

    /// What decides `serverCan`: the catalogue read at sign-in names the due date only on a server
    /// that can void, and the answer is forgotten on sign-out.
    func testTheServerIsAskedWhatItKeepsWithTheCapabilities() async throws {
        let person = #"{"user":{"id":"019f0000-0000-7000-8000-000000000011","name":"Owner","email":"owner@example.invalid","emailVerified":true},"session":{"id":"s","userId":"019f0000-0000-7000-8000-000000000011","activeOrganizationId":"019f0000-0000-7000-8000-000000000001","expiresAt":"2099-10-27T12:00:00.000Z"}}"#
        let companies = #"[{"id":"019f0000-0000-7000-8000-000000000001","name":"Fixture workspace"}]"#
        let features = #"{"organizationId":"019f0000-0000-7000-8000-000000000001","evaluatedAt":"2026-10-26T12:00:00.000Z","features":{}}"#
        func catalog(_ resources: String) -> String {
            #"{"authority":{"actorId":"019f0000-0000-7000-8000-000000000011","organizationId":"019f0000-0000-7000-8000-000000000001","policyVersion":1,"generation":"g"},"capabilities":["invoice.void"],"resources":\#(resources),"views":[]}"#
        }
        for (resources, can) in [(#"[{"id":"invoices","fields":[{"id":"invoices.status"},{"id":"invoices.due_date","label":"Due"}]}]"#, true),
                                 (#"[{"id":"invoices","fields":[{"id":"invoices.status"}]},{"id":"jobs"},{"id":"odd","fields":"none"}]"#, false),
                                 ("[]", false)] {
            let api = APIClient(session: URLProtocolFixture.session([
                .init(200, person), .init(200, companies), .init(200, catalog(resources)), .init(200, features),
            ]), baseURL: "https://app.thorbis.com")
            let session = SessionController(api: api, defaults: try XCTUnwrap(UserDefaults(suiteName: "thorbis.void.tests.\(UUID().uuidString)")))
            await session.restore()
            XCTAssertEqual(session.phase, .ready)
            XCTAssertEqual(session.serverVoidsInvoices, can, resources)
        }
    }

    func testAnAnswerThatIsNotTheVoidedInvoiceIsNotBelieved() async throws {
        let api = APIClient(session: URLProtocolFixture.session([.init(200, try json("issued"))]), baseURL: "https://app.thorbis.com")
        do { _ = try await api.voidFieldInvoice(id, reason: "Billed twice"); XCTFail("believed") }
        catch { XCTAssertTrue(InvoiceVoiding.problem(error).contains("Pull down to refresh")) }
    }

    func testALostAnswerNeverPromisesItIsNotVoid() {
        XCTAssertTrue(InvoiceVoiding.problem(URLError(.timedOut)).contains("may already be void"))
        XCTAssertTrue(InvoiceVoiding.problem(URLError(.notConnectedToInternet)).contains("needs a connection"))
    }

    // MARK: Fixtures

    private func offer(_ invoice: InvoiceRecord, allowed: Bool = true, serverCan: Bool = true, offline: Bool = false,
                       paymentWaiting: Bool = false) -> InvoiceVoiding.Offer {
        InvoiceVoiding.offer(invoice, allowed: allowed, serverCan: serverCan, offline: offline, paymentWaiting: paymentWaiting)
    }

    private func defaults() throws -> UserDefaults {
        let suite = "thorbis.void.tests.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        return try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    private func outbox() throws -> FieldOutbox {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("void-tests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let box = FieldOutbox(directory: directory, defaults: try defaults())
        box.bind(actorID: "019f0000-0000-7000-8000-000000000011", organizationID: "019f0000-0000-7000-8000-000000000001")
        return box
    }

    private func json(_ status: String, paid: Int = 0, scheduleID: String? = nil) throws -> String {
        var fields: [String: Any] = [
            "id": id, "organizationId": "o", "customerId": "c", "createdByUserId": "u", "origin": "job_completion",
            "sourceOperationKey": "k", "status": status, "linesRevision": 1, "amountPaid": paid, "currency": "USD",
            "createdAt": "2026-12-25T12:00:00Z", "updatedAt": "2026-12-25T12:00:00Z",
            "lines": [["id": "l", "description": "Water heater", "quantity": 1, "unitPrice": ["amount": 48_000, "currency": "USD"]]],
        ]
        if let scheduleID { fields["scheduleId"] = scheduleID }
        return try XCTUnwrap(String(data: JSONSerialization.data(withJSONObject: fields), encoding: .utf8))
    }

    private func invoice(_ status: String, paid: Int = 0, scheduleID: String? = nil) throws -> InvoiceRecord {
        try JSONDecoder().decode(InvoiceRecord.self, from: Data(try json(status, paid: paid, scheduleID: scheduleID).utf8))
    }
}
