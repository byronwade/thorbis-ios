import XCTest
@testable import Thorbis

/// The activity trail's words, with the names and sentences the server sends
/// (services/api/src/composition/activity.ts `describe`).
final class ActivityWordsTests: XCTestCase {
    /// What the server sends for an event it has no sentence for.
    private func unnamed(_ action: String) -> String {
        action.replacingOccurrences(of: ".", with: " ").replacingOccurrences(of: "_", with: " ")
    }
    private func shown(_ action: String, _ description: String? = nil) -> String? {
        ActivityWords.sentence(action: action, description: description ?? unnamed(action))
    }

    func testTheReportedNamesReadAsWords() {
        XCTAssertEqual(shown("estimate.action_token_minted", "estimate action token minted"), "Approval link created")
        XCTAssertEqual(shown("commercial_document.issued", "commercial document issued"), "Final copy saved")
        XCTAssertEqual(shown("invoice.discounted", "invoice discounted"), "Discount added")
    }

    /// Every event the server's code writes on an estimate or an invoice.
    func testNoEstimateOrInvoiceEventShowsItsInternalName() {
        let actions = [
            "estimate.created", "estimate.revised", "estimate.sent", "estimate.action_token_minted", "estimate.viewed", "estimate.approved",
            "estimate.declined", "estimate.changes_requested", "estimate.document_rendered", "estimate.revision_document_rendered",
            "job.estimate_linked", "commercial_document.issued", "commercial_document.rendered",
            "invoice.created", "invoice.issued", "invoice.lines_updated", "invoice.discounted", "invoice.customer_authorized",
            "invoice.voided", "invoice.document_rendered", "invoice.payment_reversed", "invoice.payment_reversal_voided",
            "billing_schedule.billed", "billing_schedule.deposit_billed", "billing_schedule.retainage_released",
            "payment.recorded", "payment.refunded", "payment.partially_refunded", "payment.refund_failed", "payment.pay_link_opened",
            "payment.pay_link_closed", "payment.card_present_intent_opened", "payment.card_present_intent_closed",
            "payment.refund_requested", "payment.refund_refused", "payment.disputed", "payment.dispute_closed", "payment_receipt.requested",
            "financing.application_prepared", "financing.application_sent", "financing.application_approved", "financing.application_funded",
            "financing.application_declined", "financing.application_expired", "financing.application_canceled", "financing.application_failed",
            "document_dispatch.requested", "document_dispatch.provider_accepted", "document_dispatch.failed", "document_dispatch.unresolved",
        ]
        // Two names that already read as words.
        let plainAlready = ["financing.application_expired", "financing.application_canceled"]
        for action in actions {
            let words = shown(action)
            XCTAssertNotNil(words, action)
            let fallback = unnamed(action)
            // "Estimate created" is the plain phrase and the name both; anything else must be written out.
            if words?.lowercased() == fallback, !plainAlready.contains(action) {
                XCTAssertEqual(fallback.split(separator: " ").count, 2, action)
            }
            XCTAssertEqual(words?.first?.isUppercase, true, action)
        }
    }

    func testTheSoftwaresOwnStepsAreLeftOut() {
        XCTAssertNil(shown("payment.terminal_connection_token_issued"))
        XCTAssertNil(shown("commercial_document.previewed"))
        XCTAssertNil(shown("commercial_document.verified"))
    }

    func testTheServersSentencesStay() {
        for sentence in ["Payment of $480.00 recorded", "Invoice lines updated \u{2014} total $90.00 \u{2192} $120.00", "Estimate approved"] {
            XCTAssertEqual(shown("payment.recorded", sentence), sentence)
        }
        // Better words on the server reach this app without an update.
        XCTAssertEqual(shown("invoice.discounted", "Discount of $25.00 added"), "Discount of $25.00 added")
        XCTAssertEqual(shown("invoice.document_rendered", "Document rendered as PDF"), "PDF created")
        XCTAssertEqual(shown("payment.pay_link_opened", "Card pay link opened for $250.00"), "Payment link created for $250.00")
        XCTAssertEqual(shown("payment_receipt.requested", "Receipt for $25.00 queued to email"), "Receipt for $25.00 on its way by email")
        XCTAssertEqual(shown("document_dispatch.requested", "Invoice email queued"), "Invoice on its way by email")
    }

    /// The server's own sentences about refunds and disputes already read as words.
    func testRefundsAndDisputesReadAsTheServerSaysThem() {
        for (action, sentence) in [
            ("payment.refund_requested", "Refund of $25.00 sent to Stripe"),
            ("payment.refund_refused", "Stripe did not make the refund of $25.00. No money was moved"),
            ("payment.disputed", "The customer's bank disputed $480.00 of the card payment. Answer it in Stripe"),
            ("payment.dispute_closed", "Dispute of $480.00 won. The money stays with you"),
        ] { XCTAssertEqual(shown(action, sentence), sentence) }
    }

    /// A payment's Refund now says how much may go back. The entry and its action read as before,
    /// and the app keeps its one way to refund, on the payment itself.
    func testARefundThatNamesItsLimitStillReads() throws {
        let data = Data(#"""
        {"id":"1","action":"payment.recorded","description":"Payment of $120.00 recorded","occurredAt":"2026-12-26T10:00:00Z",
         "related":{"payment":"p1","invoice":"i1"},
         "actions":[{"id":"payment.refund","label":"Refund payment","command":"payments.refund","confirmation":"high_risk",
                     "requiresReason":true,"reasonLength":{"min":3,"max":2000},"requiresOnline":true,
                     "amount":{"max":7000,"currency":"USD"},
                     "request":{"method":"POST","path":"/v1/payments/p1/refund","body":{}}}]}
        """#.utf8)
        let item = try JSONDecoder().decode(RecordActivityItem.self, from: data)
        XCTAssertEqual(item.actions.map(\.command), ["payments.refund"])
        XCTAssertNil(item.actions.first?.step(jobID: "j1"))
        XCTAssertEqual(item.related["payment"], "p1")
    }

    func testAnEventFromANewerServerIsStillListed() {
        XCTAssertEqual(shown("estimate.option_chosen"), "Estimate option chosen")
        XCTAssertEqual(shown("invoice.discounted", " "), "Discount added")
    }

    func testReadableKeepsOrderAndDetailsAndDropsOnlyTheSoftwaresSteps() throws {
        let data = Data(#"""
        [{"id":"3","action":"payment.terminal_connection_token_issued","description":"payment terminal connection token issued","actorType":"user","occurredAt":"2026-12-01T10:00:00Z"},
         {"id":"2","action":"invoice.discounted","description":"invoice discounted","actorType":"user","occurredAt":"2026-12-01T09:00:00Z","reason":"Repeat customer"},
         {"id":"1","action":"invoice.issued","description":"Invoice issued","actorType":"automation","occurredAt":"2026-12-01T08:00:00Z"}]
        """#.utf8)
        let items = RecordActivityItem.readable(try JSONDecoder().decode([RecordActivityItem].self, from: data))
        XCTAssertEqual(items.map(\.id), ["2", "1"])
        XCTAssertEqual(items.map(\.description), ["Discount added", "Invoice issued"])
        XCTAssertEqual(items.first?.reason, "Repeat customer")
    }

    func testOnlySomeoneOtherThanAPersonIsNamed() {
        XCTAssertNil(ActivityWords.actor("user"))
        XCTAssertNil(ActivityWords.actor("service"))
        XCTAssertEqual(ActivityWords.actor("automation"), "Automatic")
        XCTAssertEqual(ActivityWords.actor("operator"), "Thorbis support")
    }
}
