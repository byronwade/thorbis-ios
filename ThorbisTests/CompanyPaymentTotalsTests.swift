import XCTest
@testable import Thorbis

/// "Collected" on Money, Payments and Home counts what each payment still brings in, as the web does.
final class CompanyPaymentTotalsTests: XCTestCase {
    private func payment(_ id: String, amount: Int, refunded: Int = 0, status: String = "recorded",
                         method: String = "cash") -> CompanyPayment {
        CompanyPayment(id: id, invoiceID: "i", amount: amount, refundedAmount: refunded, method: method, status: status,
                       recordedAt: "2026-11-21T12:00:00Z")
    }

    func testAPartRefundCountsWhatIsLeft() {
        XCTAssertEqual(payment("a", amount: 10_000, refunded: 2_500).net, 7_500)
        XCTAssertEqual(payment("b", amount: 10_000).net, 10_000)
        XCTAssertEqual(payment("c", amount: 10_000, refunded: 10_000, status: "refunded").net, 0)
    }

    func testCollectedSumsEveryPaymentNetOfRefunds() {
        let payments = [payment("a", amount: 10_000, refunded: 2_500), payment("b", amount: 4_000),
                        payment("c", amount: 6_000, refunded: 6_000, status: "refunded")]
        XCTAssertEqual(CompanyPayment.collected(payments), 11_500)
        XCTAssertEqual(CompanyPayment.collected([]), 0)
    }

    func testARefundLargerThanThePaymentNeverCountsBelowZero() {
        XCTAssertEqual(payment("a", amount: 1_000, refunded: 1_500).net, 0)
    }

    func testAPartRefundKeepsWhatIsLeftAndAFullRefundKeepsNothing() {
        let part = payment("a", amount: 10_000, refunded: 2_500)
        XCTAssertEqual(part.kept, 7_500)
        XCTAssertTrue(part.refunded)
        XCTAssertFalse(part.fullyRefunded)
        let full = payment("b", amount: 6_000, refunded: 6_000, status: "refunded")
        XCTAssertEqual(full.kept, 0)
        XCTAssertTrue(full.fullyRefunded)
        // Marked refunded with no amount recorded: all of it went back.
        XCTAssertEqual(payment("c", amount: 6_000, status: "refunded").wentBack, 6_000)
        XCTAssertTrue(payment("c", amount: 6_000, status: "refunded").fullyRefunded)
        XCTAssertEqual(payment("d", amount: 6_000).wentBack, 0)
    }

    func testCardAndBankHoldsWhatTheCardProcessorTookIn() {
        XCTAssertTrue(payment("a", amount: 100, method: "card").isCardOrBank)
        XCTAssertTrue(payment("b", amount: 100, method: "ach").isCardOrBank)
        XCTAssertFalse(payment("c", amount: 100, method: "check").isCardOrBank)
        XCTAssertFalse(payment("d", amount: 100, refunded: 100, status: "refunded", method: "card").isCardOrBank)
    }

    @MainActor
    func testACustomersPaymentsAreAskedForByInvoice() async throws {
        let invoice = "00000000-0000-4000-8000-000000000001"
        let body = #"{"items":[{"id":"old","fields":{"payments.invoice_id":"00000000-0000-4000-8000-000000000001","payments.amount":"5000","payments.method":"check","payments.status":"recorded","payments.refunded_amount":"0","payments.recorded_at":"2026-12-01T12:00:00Z"}},{"id":"new","fields":{"payments.invoice_id":"00000000-0000-4000-8000-000000000001","payments.amount":"9000","payments.method":"card","payments.status":"recorded","payments.refunded_amount":"0","payments.recorded_at":"2026-12-20T12:00:00Z"}}],"nextCursor":null}"#
        let api = APIClient(session: URLProtocolFixture.session([.init(200, body)]), baseURL: "https://app.thorbis.com")
        let read = try await api.payments(onInvoices: [invoice])
        XCTAssertEqual(read.payments.map(\.id), ["new", "old"])
        XCTAssertTrue(read.complete)
        let url = try XCTUnwrap(URLProtocolFixture.recorded.first?.url)
        XCTAssertEqual(url.path, "/v1/query")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items.first { $0.name == "resourceId" }?.value, "payments")
        XCTAssertEqual(items.first { $0.name == "filter" }?.value, APIClient.relationFilter("payments.invoice_id", ids: [invoice]))
    }

    @MainActor
    func testACustomerWithNoInvoicesAsksTheServerNothing() async throws {
        let api = APIClient(session: URLProtocolFixture.session([]), baseURL: "https://app.thorbis.com")
        let read = try await api.payments(onInvoices: [])
        XCTAssertTrue(read.payments.isEmpty)
        XCTAssertTrue(read.complete)
        XCTAssertEqual(URLProtocolFixture.recorded.count, 0)
    }
}
