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
