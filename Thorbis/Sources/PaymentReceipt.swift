import SwiftUI

extension APIClient {
    struct PaymentReceiptSent: Decodable { let recipientAddress: String }

    /// POST /v1/payments/{id}/email: the customer gets the receipt this payment already emailed once.
    /// The caller keeps the key until the send is answered (`RetryKey`), as with an estimate's email.
    func emailPaymentReceipt(_ paymentID: String, idempotencyKey: String) async throws -> PaymentReceiptSent {
        struct Body: Encodable { let idempotencyKey: String }
        return try await send("POST", "/v1/payments/\(PaymentReceipt.segment(paymentID))/email", body: Body(idempotencyKey: idempotencyKey))
    }
}

/// A payment's receipt (web payment-receipt.tsx): the one place staff save it or send it again.
enum PaymentReceipt {
    /// The payment ID as one path segment: anything that could end the segment is escaped. The two
    /// paths are written out where they are used, so the route check can read them.
    static func segment(_ paymentID: String) -> String {
        paymentID.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-"))) ?? ""
    }

    /// Why the receipt could not be emailed, in words that say what to do next.
    static func refusal(_ error: Error) -> String {
        if error.isConnectivityFailure { return "Emailing needs a connection. Try again when you're back online." }
        let problem = error as? Problem
        switch problem?.code {
        case "payment_refunded": return "This payment was refunded in full, so its receipt can't be emailed again."
        case "recipient_missing": return "The customer has no email on file. Add one, then try again."
        case "dispatch_in_flight": return "This receipt is already on its way. Try again in a minute."
        case "email_not_ready": return "Your company's sending email is not set up yet. Set it up in Settings, then try again."
        default: break
        }
        if problem?.status == 403 { return "Your role can't email receipts. Ask your office." }
        return error.localizedDescription
    }
}

/// Two rows on a payment's details: see the receipt as the customer gets it, or email it again.
struct PaymentReceiptCard: View {
    let paymentID: String
    let canEmail: Bool
    let api: APIClient
    @Environment(\.noSignal) private var noSignal
    @State private var emailing = false
    @State private var emailKey = RetryKey<String>()
    @State private var emailedTo: String?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PaperCard {
                VStack(spacing: 0) {
                    NavigationLink {
                        CommercialDocumentView(path: "/v1/payments/\(PaymentReceipt.segment(paymentID))/document")
                            .toolbar(.visible, for: .navigationBar)
                            .thorbisBackButton()
                    } label: {
                        PaperMenuRow("View receipt", symbol: "doc.text", filled: true)
                    }
                    .buttonStyle(RowPressStyle())
                    .accessibilityIdentifier("payment-receipt-view")
                    if canEmail {
                        WellDivider(leading: PaperCardMetrics.inset)
                        Button { Task { await email() } } label: {
                            PaperMenuRow(emailing ? "Emailing\u{2026}" : "Email receipt", symbol: "envelope", filled: true)
                        }
                        .buttonStyle(RowPressStyle())
                        .disabled(emailing || noSignal)
                        .accessibilityHint(noSignal ? "Needs a connection" : "Sends the receipt to the customer's email again")
                        .accessibilityIdentifier("payment-receipt-email")
                    }
                }
            }
            if canEmail { NeedsSignalNote(words: "Emailing the receipt needs a connection.").padding(.horizontal, 4) }
            if let emailedTo {
                StateNote(tone: .done, word: "On its way", message: "The receipt is going to \(emailedTo).")
            }
            if let error { ErrorBanner(message: error) }
        }
    }

    /// Online only: the server decides the send against the customer's email and the company's sender.
    private func email() async {
        guard !emailing else { return }
        emailing = true
        defer { emailing = false }
        do {
            let sent = try await api.emailPaymentReceipt(paymentID, idempotencyKey: emailKey.key(for: paymentID))
            emailKey.settle(after: nil)
            emailedTo = sent.recipientAddress
            error = nil
        } catch is CancellationError {} catch {
            emailKey.settle(after: error)
            emailedTo = nil
            self.error = PaymentReceipt.refusal(error)
        }
    }
}
