import XCTest
@testable import Thorbis

/// Giving back part of a payment: how much may go, what is sent, and that a try whose answer was
/// lost is always the same refund. The amount and its key are what keep money from going twice.
@MainActor
final class PartialRefundTests: XCTestCase {
    private let actorID = "00000000-0000-4000-8000-000000000004"
    private let organizationID = "00000000-0000-4000-8000-000000000002"
    private let invoiceID = "00000000-0000-4000-8000-00000000000a"
    private let paymentID = "00000000-0000-4000-8000-00000000000b"
    private let reason = "One faucet was not needed."

    // MARK: What is offered

    func testAPartlyRefundedPaymentOffersOnlyWhatIsLeftAndOnlyWhereAmountsAreTaken() {
        XCTAssertTrue(makeModel(payment: payment(refundedAmount: 500)).canOfferRefund)
        XCTAssertEqual(makeModel(payment: payment(refundedAmount: 500)).refundCents, 2_000)
        XCTAssertFalse(makeModel(payment: payment(refundedAmount: 500), offersAmount: false).canOfferRefund)
        XCTAssertFalse(makeModel(payment: payment(refundedAmount: 2_500)).canOfferRefund)
        XCTAssertFalse(makeModel(payment: payment(status: .refunded, refundedAmount: 2_500)).canOfferRefund)
    }

    func testTheAmountMustBeSomethingAndNoMoreThanIsLeft() {
        let model = makeModel(payment: payment(refundedAmount: 500))
        model.updateReasonDraft(reason)
        XCTAssertNil(model.amountProblem)
        XCTAssertTrue(model.canSubmitRefund)

        for text in ["", "0", "0.00", "ten", "5.005"] {
            model.updateAmountDraft(text)
            XCTAssertEqual(model.amountProblem, "Enter how much to give back, like 45.00.", text)
            XCTAssertFalse(model.canSubmitRefund, text)
        }
        model.updateAmountDraft("20.01")
        XCTAssertEqual(model.amountProblem, "Only \(money(2_000, currency: "USD")) of this payment is left to refund.")
        XCTAssertFalse(model.canSubmitRefund)
        model.updateAmountDraft("20")
        XCTAssertNil(model.amountProblem)
        XCTAssertTrue(model.canSubmitRefund)
    }

    func testWhatIsKeptComesFromTheListElseFromWhatWentBack() {
        XCTAssertEqual(payment().kept.amount, 2_500)
        XCTAssertEqual(payment(refundedAmount: 700).kept.amount, 1_800)
        XCTAssertEqual(payment(refundedAmount: 700, netAmount: 1_750).kept.amount, 1_750)
        XCTAssertEqual(payment(status: .refunded).kept.amount, 0)
    }

    // MARK: What is sent

    func testPartOfAPaymentGoesWithItsAmountAndAKey() async throws {
        let model = makeModel(answers: [.init(200, paymentJSON(refunded: 1_000))])
        model.updateReasonDraft(reason)
        model.updateAmountDraft("10.00")

        let done = await model.submitRefund()

        XCTAssertTrue(done, model.errorMessage ?? "")
        let sent = try refundBodies()
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent[0].amount, FieldMoney(amount: 1_000, currency: "USD"))
        XCTAssertEqual(sent[0].reason, reason)
        XCTAssertGreaterThanOrEqual(sent[0].idempotencyKey?.count ?? 0, 8)
        XCTAssertTrue(model.didComplete)
        XCTAssertEqual(model.completedAmount?.amount, 1_000)
        XCTAssertEqual(model.payment.kept.amount, 1_500)
        XCTAssertEqual(model.payment.statusWord(kept: "Recorded"), "Partly refunded")
        XCTAssertNil(model.intent)

        // What is left can still go back, as a new refund.
        model.startAnother()
        XCTAssertFalse(model.didComplete)
        XCTAssertEqual(model.amountDraft, "15.00")
        XCTAssertTrue(model.canOfferRefund)
    }

    /// The server answers a repeat of a whole refund from the payment itself, and only when no
    /// amount came with it.
    func testTheWholeOfAnUntouchedPaymentGoesWithoutAnAmount() async throws {
        let model = makeModel(answers: [.init(200, paymentJSON(refunded: 2_500, status: "refunded"))])
        model.updateReasonDraft(reason)
        XCTAssertEqual(model.amountDraft, "25.00")

        let done = await model.submitRefund()

        XCTAssertTrue(done, model.errorMessage ?? "")
        let sent = try refundBodies()
        XCTAssertNil(sent[0].amount)
        XCTAssertNil(sent[0].idempotencyKey)
        XCTAssertEqual(model.completedAmount?.amount, 2_500)
    }

    func testAllThatIsLeftOfAPartlyRefundedPaymentCarriesItsAmount() async throws {
        let model = makeModel(answers: [.init(200, paymentJSON(refunded: 2_500, status: "refunded"))],
                              payment: payment(refundedAmount: 1_000))
        model.updateReasonDraft(reason)

        let done = await model.submitRefund()

        XCTAssertTrue(done, model.errorMessage ?? "")
        let sent = try refundBodies()
        XCTAssertEqual(sent[0].amount?.amount, 1_500)
        XCTAssertNotNil(sent[0].idempotencyKey)
        XCTAssertEqual(model.completedAmount?.amount, 1_500)
    }

    func testAServerThatTakesNoAmountsIsNeverSentOne() async throws {
        let model = makeModel(answers: [.init(200, paymentJSON(refunded: 2_500, status: "refunded"))],
                              offersAmount: false)
        model.updateReasonDraft(reason)
        model.updateAmountDraft("10.00")

        _ = await model.submitRefund()

        let sent = try refundBodies()
        XCTAssertNil(sent[0].amount)
        XCTAssertNil(sent[0].idempotencyKey)
    }

    // MARK: The same refund again

    func testALostAnswerIsAskedAgainWithTheSameAmountAndKey() async throws {
        let store = MemoryStore()
        let model = makeModel(answers: [URLProtocolFixture.timedOut,
                                        .init(200, paymentJSON(refunded: 1_000))], store: store)
        model.updateReasonDraft(reason)
        model.updateAmountDraft("10.00")

        let first = await model.submitRefund()
        XCTAssertFalse(first)
        XCTAssertEqual(model.intent?.state, .uncertain)
        XCTAssertEqual(store.saved?.amountCents, 1_000)
        XCTAssertEqual(store.saved?.refundedBefore, 0)

        // Nothing about it can be changed while it may have gone through.
        model.updateAmountDraft("12.00")
        XCTAssertEqual(model.amountDraft, "10.00")

        let second = await model.checkRefundStatus()
        XCTAssertTrue(second, model.errorMessage ?? "")
        let sent = try refundBodies()
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(sent[0].idempotencyKey, sent[1].idempotencyKey)
        XCTAssertEqual(sent[1].amount?.amount, 1_000)
        XCTAssertNil(store.saved)
    }

    func testAScreenOpenedAgainStillAsksWithTheSameKey() async throws {
        let store = MemoryStore()
        store.saved = FieldPaymentRefundIntent(reason: reason, state: .uncertain, amountCents: 1_000,
                                               idempotencyKey: "refund-key-0001", refundedBefore: 0)
        let model = makeModel(answers: [.init(200, paymentJSON(refunded: 1_000))], store: store)

        let done = await model.checkRefundStatus()

        XCTAssertTrue(done, model.errorMessage ?? "")
        XCTAssertEqual(try refundBodies().first?.idempotencyKey, "refund-key-0001")
    }

    func testARefusedAmountKeepsItsKeyAndAnotherAmountGetsItsOwn() async throws {
        let refusal = conflict("The Stripe balance is too low for this refund. No money was moved. Add money in Stripe or try again after the next payments.")
        let model = makeModel(answers: [refusal, page(refunded: 0), refusal, page(refunded: 0), refusal, page(refunded: 0)])
        model.updateReasonDraft(reason)
        model.updateAmountDraft("10.00")

        _ = await model.submitRefund()
        XCTAssertEqual(model.intent?.state, .draft, "a refusal that moved no money can be corrected")
        XCTAssertEqual(model.amountDraft, "10.00")
        XCTAssertTrue(model.errorMessage?.contains("The Stripe balance is too low") == true)
        _ = await model.submitRefund()
        model.updateAmountDraft("8.00")
        _ = await model.submitRefund()

        let sent = try refundBodies()
        XCTAssertEqual(sent.count, 3)
        XCTAssertEqual(sent[0].idempotencyKey, sent[1].idempotencyKey)
        XCTAssertNotEqual(sent[1].idempotencyKey, sent[2].idempotencyKey)
        XCTAssertEqual(sent[2].amount?.amount, 800)
    }

    func testAnAmountOverWhatIsLeftReadsWhatIsLeftNow() async {
        let model = makeModel(answers: [conflict("Only $5.00 of this payment is left to refund."), page(refunded: 2_000)])
        model.updateReasonDraft(reason)
        model.updateAmountDraft("10.00")

        let done = await model.submitRefund()

        XCTAssertFalse(done)
        XCTAssertEqual(model.intent?.state, .draft)
        XCTAssertEqual(model.payment.kept.amount, 500)
        XCTAssertNotNil(model.amountProblem)
        XCTAssertTrue(model.errorMessage?.contains("left to refund") == true)
    }

    /// Cash given back twice is money lost, so a request that may have arrived is never a draft.
    func testCashThatMayHaveBeenSentStaysUnconfirmed() async {
        let model = makeModel(answers: [URLProtocolFixture.offline], payment: payment(method: "cash"))
        model.updateReasonDraft(reason)
        model.updateAmountDraft("10.00")

        _ = await model.submitRefund()

        XCTAssertEqual(model.intent?.state, .uncertain)
        XCTAssertEqual(model.errorMessage, RefundSendFailure.lostConnectionMessage)
    }

    func testASavedAmountIsNotSentToAServerThatWouldGiveBackEverything() async throws {
        let store = MemoryStore()
        store.saved = FieldPaymentRefundIntent(reason: reason, state: .uncertain, amountCents: 1_000,
                                               idempotencyKey: "refund-key-0001", refundedBefore: 0)
        let model = makeModel(answers: [], store: store, offersAmount: false)

        let done = await model.checkRefundStatus()

        XCTAssertFalse(done)
        XCTAssertEqual(try refundBodies().count, 0)
        XCTAssertEqual(model.errorMessage, InvoicePaymentRefundModel.amountNotTakenMessage)
        XCTAssertEqual(store.saved?.state, .uncertain)
    }

    func testARefundTheServerCanNoLongerRepeatMayBePutAside() async {
        let store = MemoryStore()
        store.saved = FieldPaymentRefundIntent(reason: reason, state: .uncertain, amountCents: 1_000,
                                               idempotencyKey: "refund-key-0001", refundedBefore: 0)
        let model = makeModel(answers: [
            conflict("This refund was sent more than a day ago and never confirmed. Check it in Stripe before you refund again."),
            page(refunded: 0),
        ], store: store)

        _ = await model.checkRefundStatus()
        XCTAssertEqual(model.intent?.state, .uncertain)
        XCTAssertTrue(model.needsStripeCheck)

        // The read that follows every unconfirmed answer keeps the way out open.
        _ = await model.readPaymentAfterUnconfirmedRefund()
        XCTAssertTrue(model.canDiscardUnconfirmed)
        model.discardSavedIntent()
        XCTAssertNil(store.saved)
        XCTAssertFalse(model.needsStripeCheck)
    }

    // MARK: What the payment itself says

    func testAFreshReadTellsAPartRefundApartFromOneThatDidNotHappen() {
        let mine = payment(refundedAmount: 500)
        let request = FieldPaymentRefundIntent(reason: reason, state: .uncertain, amountCents: 1_000,
                                               idempotencyKey: "refund-key-0001", refundedBefore: 500)
        guard case .notRefunded = RefundPaymentRead.verdict([payment(refundedAmount: 500)], for: mine, request: request) else {
            return XCTFail("nothing more went back")
        }
        guard case .refunded = RefundPaymentRead.verdict([payment(refundedAmount: 1_500)], for: mine, request: request) else {
            return XCTFail("this refund went back")
        }
        guard case .unknown = RefundPaymentRead.verdict([payment(refundedAmount: 700)], for: mine, request: request) else {
            return XCTFail("another refund went back, which says nothing about this one")
        }
    }

    func testAPendingRefundThePaymentAlreadyShowsIsNoLongerPending() {
        let store = MemoryStore()
        store.saved = FieldPaymentRefundIntent(reason: reason, state: .pending, amountCents: 1_000,
                                               idempotencyKey: "refund-key-0001", refundedBefore: 0)
        XCTAssertEqual(makeModel(store: store).intent?.state, .pending)
        XCTAssertNil(makeModel(payment: payment(refundedAmount: 1_000), store: store).intent)
        XCTAssertNil(store.saved)
    }

    func testARefundSavedBeforeAmountsStillLoads() throws {
        let old = Data(#"{"reason":"Charged twice.","state":"uncertain"}"#.utf8)
        let intent = try JSONDecoder().decode(FieldPaymentRefundIntent.self, from: old)
        XCTAssertEqual(intent, FieldPaymentRefundIntent(reason: "Charged twice.", state: .uncertain))
        XCTAssertNil(intent.amountCents)
    }

    func testADraftKeepsItsAmountForNextTime() {
        let store = MemoryStore()
        let model = makeModel(store: store)
        model.updateReasonDraft(reason)
        model.updateAmountDraft("12.50")
        XCTAssertEqual(store.saved?.amountCents, 1_250)
        XCTAssertEqual(makeModel(store: store).amountDraft, "12.50")
    }

    // MARK: Fixtures

    private struct SentRefund: Decodable {
        let reason: String
        let amount: FieldMoney?
        let idempotencyKey: String?
    }

    private func refundBodies() throws -> [SentRefund] {
        try URLProtocolFixture.recorded.filter { $0.method == "POST" }
            .map { try JSONDecoder().decode(SentRefund.self, from: XCTUnwrap($0.body)) }
    }

    private func makeModel(answers: [URLProtocolFixture.Reply] = [], payment: FieldPaymentRecord? = nil,
                           store: MemoryStore? = nil, offersAmount: Bool = true) -> InvoicePaymentRefundModel {
        InvoicePaymentRefundModel(
            api: APIClient(session: URLProtocolFixture.session(answers), baseURL: "https://app.thorbis.com"),
            actorID: actorID, payment: payment ?? self.payment(), intentStore: store ?? MemoryStore(), offersAmount: offersAmount
        )
    }

    private func payment(method: String = "card", status: FieldPaymentStatus = .recorded,
                         refundedAmount: Int? = nil, netAmount: Int? = nil) -> FieldPaymentRecord {
        FieldPaymentRecord(
            id: paymentID, organizationId: organizationID, invoiceId: invoiceID,
            amount: FieldMoney(amount: 2_500, currency: "USD"), method: method, status: status,
            collectionEvidence: .unclassifiedLegacy, idempotencyKey: "payment-key",
            recordedAt: "2026-10-26T12:30:00Z", refundedAmount: refundedAmount,
            netAmount: netAmount.map { FieldMoney(amount: $0, currency: "USD") }, refundedAt: nil
        )
    }

    /// A payment as the refund route answers it: what went back, and no `netAmount`.
    private func paymentJSON(refunded: Int, status: String = "recorded") -> String {
        #"{"id":"\#(paymentID)","organizationId":"\#(organizationID)","invoiceId":"\#(invoiceID)","amount":{"amount":2500,"currency":"USD"},"method":"card","status":"\#(status)","collectionEvidence":{"purpose":"unclassified_legacy"},"idempotencyKey":"payment-key","recordedAt":"2026-10-26T12:30:00Z","refundedAmount":\#(refunded)}"#
    }

    private func page(refunded: Int) -> URLProtocolFixture.Reply {
        .init(200, #"{"items":["# + paymentJSON(refunded: refunded) + #"],"nextCursor":null}"#)
    }

    private func conflict(_ detail: String) -> URLProtocolFixture.Reply {
        .init(409, #"{"title":"conflict","status":409,"detail":"\#(detail)","category":"conflict"}"#)
    }

    private final class MemoryStore: PaymentRefundIntentStoring {
        var saved: FieldPaymentRefundIntent?
        func load(actorID: String, organizationID: String, paymentID: String) throws -> FieldPaymentRefundIntent? { saved }
        func save(_ intent: FieldPaymentRefundIntent, actorID: String, organizationID: String, paymentID: String) throws { saved = intent }
        func remove(actorID: String, organizationID: String, paymentID: String) throws { saved = nil }
    }
}
