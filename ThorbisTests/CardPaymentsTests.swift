import XCTest
@testable import Thorbis

/// A company that can't take cards: one refusal is enough to stop offering them, in the server's
/// own sentence, and only for that company, until something says cards work.
@MainActor
final class CardPaymentsTests: XCTestCase {
    private let company = "019f0000-0000-7000-8000-000000000001"
    private let sentence = "Card payments are not ready for this company yet. An owner can finish the setup in Settings."

    func testOnlyTheServersOwnCodeMeansTheCompanyCannotTakeCards() {
        XCTAssertEqual(CardPayments.refusal(problem(sentence, code: "card_payments_not_ready")), sentence)
        XCTAssertEqual(CardPayments.refusal(problem(nil, code: "card_payments_not_ready")), CardPayments.notReadyWords)
        // The server that is live today sends no code; an invoice's own conflict is not the company's.
        XCTAssertNil(CardPayments.refusal(problem("This invoice is already paid.", code: nil)))
        XCTAssertNil(CardPayments.refusal(problem("Reload.", code: "stale_draft")))
        XCTAssertNil(CardPayments.refusal(URLError(.timedOut)))
    }

    func testARefusedPayLinkKeepsItsCodeAndSentence() async {
        let api = APIClient(session: URLProtocolFixture.session([.init(409, refusalJSON)]), baseURL: "https://app.thorbis.com")
        do { _ = try await api.openFieldPayLink("019f0000-0000-7000-8000-0000000000a1"); XCTFail("opened") }
        catch { XCTAssertEqual(CardPayments.refusal(error), sentence) }
    }

    func testARefusalIsKeptForTheCompanyUntilCardsWork() async throws {
        let session = try await signedIn(["invoice.payment.create"])
        XCTAssertNil(session.cardPaymentsRefusal)
        XCTAssertFalse(session.noteCardPayments(problem("This invoice is already paid.", code: nil)))
        XCTAssertNil(session.cardPaymentsRefusal)

        XCTAssertTrue(session.noteCardPayments(problem(sentence, code: "card_payments_not_ready")))
        XCTAssertEqual(session.cardPaymentsRefusal, sentence)
        XCTAssertEqual(session.cardPaymentsOff, [company: sentence])

        session.cardPaymentsWork()
        XCTAssertNil(session.cardPaymentsRefusal)
    }

    func testAnOwnersCheckAsksThePaymentSetup() async throws {
        let session = try await signedIn(["invoice.payment.create", "organization.settings.edit"])
        XCTAssertTrue(session.canSetUpCardPayments)
        session.noteCardPayments(problem(sentence, code: "card_payments_not_ready"))

        await session.tryCardsAgain(api: client([.init(200, readiness(ready: false))]))
        XCTAssertEqual(session.cardPaymentsRefusal, sentence, "the setup says cards are still off")
        XCTAssertEqual(URLProtocolFixture.recorded.map { $0.url?.path }, ["/v1/organization/merchant-readiness"])

        await session.tryCardsAgain(api: client([URLProtocolFixture.offline]))
        XCTAssertEqual(session.cardPaymentsRefusal, sentence, "no answer changes nothing")

        await session.tryCardsAgain(api: client([.init(200, readiness(ready: true))]))
        XCTAssertNil(session.cardPaymentsRefusal)
    }

    func testSomeoneWhoMayNotReadTheSetupLetsTheNextChargeAsk() async throws {
        let session = try await signedIn(["invoice.payment.create"])
        session.noteCardPayments(problem(sentence, code: "card_payments_not_ready"))
        let api = client([])

        // Opening the sheet again leaves it as it was; only asking brings the card ways back.
        await session.refreshCardPayments(api: api)
        XCTAssertEqual(session.cardPaymentsRefusal, sentence)
        await session.tryCardsAgain(api: api)
        XCTAssertNil(session.cardPaymentsRefusal)
        XCTAssertTrue(URLProtocolFixture.recorded.isEmpty)
    }

    func testOnlyThePayLinkAndTapToPayChargeACard() {
        for option in [InvoiceCollectionOption.tapToPay, .paymentLink] { XCTAssertTrue(option.chargesCard) }
        for option in [InvoiceCollectionOption.cash, .check, .bankTransfer, .externalCard] { XCTAssertFalse(option.chargesCard) }
    }

    /// A refund the server can't send to the card company moved nothing, so it can be tried again.
    func testARefundRefusedForTheSameReasonIsNotLeftUnconfirmed() {
        let refusal = problem("Card payments cannot be taken or refunded right now. Try again later.", code: "card_payments_not_ready")
        guard case .refusedUpFront = RefundSendFailure.of(refusal) else { return XCTFail("no money moved") }
    }

    // MARK: Fixtures

    private var refusalJSON: String {
        #"{"title":"conflict","status":409,"detail":"\#(sentence)","code":"card_payments_not_ready","category":"conflict"}"#
    }

    private func problem(_ detail: String?, code: String?) -> Problem {
        Problem(title: "conflict", status: 409, detail: detail, code: code, category: "conflict")
    }

    private func readiness(ready: Bool) -> String {
        #"{"state":"\#(ready ? "ready" : "not_started")","chargesReady":\#(ready),"payoutsReady":\#(ready),"actionRequired":false,"requirements":{"eventuallyDueCount":0,"currentlyDueCount":0,"pastDueCount":0}}"#
    }

    private func client(_ replies: [URLProtocolFixture.Reply]) -> APIClient {
        APIClient(session: URLProtocolFixture.session(replies), baseURL: "https://app.thorbis.com")
    }

    private func signedIn(_ capabilities: [String]) async throws -> SessionController {
        let person = #"{"user":{"id":"019f0000-0000-7000-8000-000000000011","name":"Owner","email":"owner@example.invalid","emailVerified":true},"session":{"id":"s","userId":"019f0000-0000-7000-8000-000000000011","activeOrganizationId":"\#(company)","expiresAt":"2099-10-27T12:00:00.000Z"}}"#
        let list = capabilities.map { "\"\($0)\"" }.joined(separator: ",")
        let catalog = #"{"authority":{"actorId":"019f0000-0000-7000-8000-000000000011","organizationId":"\#(company)","policyVersion":1,"generation":"g"},"capabilities":[\#(list)],"resources":[],"views":[]}"#
        let features = #"{"organizationId":"\#(company)","evaluatedAt":"2026-10-26T12:00:00.000Z","features":{}}"#
        let api = client([.init(200, person), .init(200, #"[{"id":"\#(company)","name":"Fixture workspace"}]"#),
                          .init(200, catalog), .init(200, features)])
        let session = SessionController(api: api, defaults: try XCTUnwrap(UserDefaults(suiteName: "thorbis.cards.tests.\(UUID().uuidString)")))
        await session.restore()
        XCTAssertEqual(session.phase, .ready)
        return session
    }
}
