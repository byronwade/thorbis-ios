import XCTest
@testable import Thorbis

@MainActor
final class PaymentReceiptTests: XCTestCase {
    private let payment = "01a2af2b-740f-7796-9d52-388d326b3597"

    func testEmailingAReceiptSendsTheKeyAndSaysWhereItWent() async throws {
        let api = APIClient(session: URLProtocolFixture.session([
            .init(201, #"{"id":"r1","status":"queued","paymentId":"p1","recipientAddress":"maya@example.com","createdAt":"2026-12-25T00:00:00.000Z","replayed":false}"#),
        ]), baseURL: "https://app.thorbis.com")

        let sent = try await api.emailPaymentReceipt(payment, idempotencyKey: "key-1")

        XCTAssertEqual(sent.recipientAddress, "maya@example.com")
        let request = try XCTUnwrap(URLProtocolFixture.recorded.first)
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.url?.path, "/v1/payments/\(payment)/email")
    }

    func testThePaymentIDStaysOnePathSegment() {
        XCTAssertEqual(PaymentReceipt.segment(payment), payment)
        let escaped = PaymentReceipt.segment("a/../b")
        XCTAssertFalse(escaped.contains("/") || escaped.contains(".."), escaped)
    }

    func testARefusalSaysWhatToDoNext() {
        func words(_ code: String, status: Int = 409) -> String {
            PaymentReceipt.refusal(Problem(title: nil, status: status, detail: "server words", code: code))
        }
        XCTAssertEqual(words("recipient_missing"), "The customer has no email on file. Add one, then try again.")
        XCTAssertEqual(words("payment_refunded"), "This payment was refunded in full, so its receipt can't be emailed again.")
        XCTAssertEqual(words("other", status: 403), "Your role can't email receipts. Ask your office.")
        XCTAssertEqual(words("other"), "server words")
    }
}
