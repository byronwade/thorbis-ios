import Foundation

/// Plain words for a record's activity trail (`GET /v1/activity`).
///
/// The server writes a sentence for the events it knows. For the rest it sends the event's own
/// name with its dots and underscores taken out ("estimate action token minted"). Every such name
/// an estimate's or an invoice's trail can hold has its words here, read from the server's audit
/// calls (domains/*/src and services/api/src/composition/commercial-documents.ts).
///
/// - A sentence the server wrote wins, so better words there reach this app without an update.
/// - A step only the software takes is left out.
/// - A name this app doesn't know yet is still listed: a trail never hides something it can't name.
enum ActivityWords {
    /// What to show for one event; nil when it is nothing a person did or needs to know.
    static func sentence(action: String, description: String) -> String? {
        if internalSteps.contains(action) { return nil }
        let written = description.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = action.replacingOccurrences(of: ".", with: " ").replacingOccurrences(of: "_", with: " ")
        guard written.isEmpty || written == name else { return clearer(written) }
        if let known = phrase(for: action) { return known }
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    /// Who did it, when it wasn't a person in the company; nil says nothing about who.
    static func actor(_ type: String) -> String? {
        switch type {
        case "automation": "Automatic"
        case "ai": "AI"
        case "operator": "Thorbis support"
        // "user" is the usual case; "service" and "provider" only name the software that wrote it down.
        default: nil
        }
    }

    /// A key for the card reader, a preview nobody kept, and a check of a saved copy.
    private static let internalSteps: Set<String> = [
        "payment.terminal_connection_token_issued", "commercial_document.previewed", "commercial_document.verified",
    ]

    /// A few of the server's own sentences say what the software did, not what happened.
    private static func clearer(_ sentence: String) -> String {
        if sentence == "Document rendered as PDF" { return "PDF created" }
        let opened = "Card pay link opened for "
        if sentence.hasPrefix(opened) { return "Payment link created for " + sentence.dropFirst(opened.count) }
        // "Receipt for $25.00 queued to email", "Invoice email queued": it is on its way, not there yet.
        for ending in [" queued to email", " email queued"] where sentence.hasSuffix(ending) {
            return sentence.dropLast(ending.count) + " on its way by email"
        }
        return sentence
    }

    private static func phrase(for action: String) -> String? {
        switch action {
        // Estimates
        case "estimate.created": "Estimate created"
        case "estimate.revised": "Estimate changed"
        case "estimate.sent": "Estimate sent"
        case "estimate.action_token_minted": "Approval link created"
        case "estimate.viewed": "Customer opened the estimate"
        case "estimate.approved": "Estimate approved"
        case "estimate.declined": "Estimate declined"
        case "estimate.changes_requested": "Customer asked for changes"
        case "estimate.document_rendered", "invoice.document_rendered", "commercial_document.rendered": "PDF created"
        case "estimate.revision_document_rendered": "PDF of an earlier version created"
        case "job.estimate_linked": "Estimate added to a job"
        // Invoices
        case "invoice.created": "Invoice created"
        case "invoice.issued": "Invoice issued"
        case "invoice.lines_updated": "Invoice items changed"
        case "invoice.discounted": "Discount added"
        case "invoice.customer_authorized": "Customer signed the invoice"
        case "invoice.voided": "Invoice voided"
        case "commercial_document.issued": "Final copy saved"
        // Billing schedules, on the invoice each one makes
        case "billing_schedule.billed": "Billed from a billing schedule"
        case "billing_schedule.deposit_billed": "Deposit billed from a billing schedule"
        case "billing_schedule.retainage_released": "Retainage released"
        // Money
        case "payment.recorded": "Payment recorded"
        case "payment.pay_link_opened": "Payment link created"
        case "payment.pay_link_closed": "Payment link closed"
        case "payment.card_present_intent_opened": "Tap to Pay started"
        case "payment.card_present_intent_closed": "Tap to Pay ended with no charge"
        case "payment.refunded": "Payment refunded"
        case "payment.partially_refunded": "Part of a payment refunded"
        case "payment.refund_failed": "Refund failed"
        case "payment.refund_requested": "Refund sent to Stripe"
        case "payment.refund_refused": "Stripe did not make the refund. No money was moved"
        case "payment.disputed": "The customer\u{2019}s bank questioned a card payment. Answer it in Stripe"
        case "payment.dispute_closed": "The customer\u{2019}s bank closed its question about a payment"
        case "payment_receipt.requested": "Receipt on its way by email"
        case "invoice.payment_reversed": "Payment reversed"
        case "invoice.payment_reversal_voided": "Failed refund put back on the invoice"
        case "financing.application_prepared": "Financing application started"
        case "financing.application_sent": "Financing application sent to the customer"
        case "financing.application_approved": "Financing approved"
        case "financing.application_funded": "Paid by financing"
        case "financing.application_declined": "Financing declined"
        case "financing.application_expired": "Financing application expired"
        case "financing.application_canceled": "Financing application canceled"
        case "financing.application_failed": "Financing application didn\u{2019}t go through"
        // Email to the customer
        case "document_dispatch.requested": "Email to the customer started"
        case "document_dispatch.provider_accepted": "Emailed to the customer"
        case "document_dispatch.failed": "Email to the customer didn\u{2019}t send"
        case "document_dispatch.unresolved": "Email to the customer may not have sent"
        default: nil
        }
    }
}

extension RecordActivityItem {
    /// The entries a person reads, in plain words; the software's own steps are left out.
    static func readable(_ items: [RecordActivityItem]) -> [RecordActivityItem] {
        items.compactMap { item in
            guard let words = ActivityWords.sentence(action: item.action, description: item.description) else { return nil }
            var item = item
            item.description = words
            return item
        }
    }
}
