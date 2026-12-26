import Foundation

/// Voiding an invoice: when the step is offered, what the person is told, and the reason it needs.
/// The server decides; it refuses while a payment is held against the invoice and says why in a
/// plain sentence, which is shown as it is.
enum InvoiceVoiding {
    /// The field a server that can void keeps on an invoice (`SessionController.serverFields`). The
    /// capability is older than the route, so on its own it does not mean the server can do it.
    static let serverField = "invoices.due_date"

    enum Offer: Equatable {
        case hidden
        /// Shown so the way out is known, with why it can't be pressed.
        case blocked(String)
        case ready
    }

    /// - Parameter paymentWaiting: money was taken on this phone and the server doesn't have it yet
    ///   (`InvoicePaymentCollectionModel.holdsUnrecordedPayment`). A void would leave that payment nowhere to go.
    static func offer(_ invoice: InvoiceRecord, allowed: Bool, serverCan: Bool, offline: Bool, paymentWaiting: Bool) -> Offer {
        guard allowed, serverCan, ["draft", "issued", "paid"].contains(invoice.status) else { return .hidden }
        // An issued bill from a billing schedule is put right on the schedule.
        if invoice.scheduleId != nil, invoice.status != "draft" { return .hidden }
        if invoice.amountPaid > 0 { return .blocked("Refund the payments first") }
        if paymentWaiting { return .blocked("A payment is waiting to record") }
        return offline ? .blocked("Needs a connection") : .ready
    }

    static func title(_ reference: String) -> String { "Void \(reference)?" }

    static func message(for invoice: InvoiceRecord) -> String {
        invoice.status == "draft"
            ? "The draft is closed and can't be issued. This can't be undone."
            : "Nobody can pay it any more, and the customer's link says it was voided. It stays in your records. This can't be undone."
    }

    static let reasonPlaceholder = "Billed twice for the same visit"
    static let missingReason = "Say why you are voiding it, in at least 3 letters."
    static let longReason = "Keep the reason under 2,000 letters."

    /// What to say when the void did not go through. The server's own sentence for a refusal; a
    /// lost answer may have voided it, so that one asks for a fresh read instead of promising either.
    static func problem(_ error: Error) -> String {
        if error.neverReachedServer { return "Voiding needs a connection. Try again when you're back online." }
        if error.isConnectivityFailure { return "The connection dropped, so this invoice may already be void. Pull down to refresh before trying again." }
        return error.localizedDescription
    }
}

extension SessionController {
    /// The connected server can void an invoice and refund part of a payment. Both arrived with due dates.
    var serverVoidsInvoices: Bool { serverFields.contains(InvoiceVoiding.serverField) }
}
