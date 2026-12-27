import SwiftUI

// What the office agrees with an account: when payment is due, how much it may owe and whether it
// pays tax (customers.create / customers.update). Shared by New customer and Edit customer.

/// A credit limit as it is typed and as the server keeps it (whole cents).
enum CustomerCreditLimit {
    /// The server's largest (MAX_CUSTOMER_CREDIT_LIMIT).
    static let maximumCents = 2_147_483_647

    /// "5000" or "5000.50", ready to edit. Empty when there is no limit.
    static func text(_ cents: Int?) -> String {
        guard let cents, cents >= 0 else { return "" }
        let dollars = cents / 100
        let rest = cents % 100
        return rest == 0 ? "\(dollars)" : "\(dollars)." + (rest < 10 ? "0\(rest)" : "\(rest)")
    }

    /// "$5,000", "5000" and "5000.50" as cents; nil for anything else.
    static func cents(_ text: String) -> Int? {
        let plain = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "$", with: "").replacingOccurrences(of: ",", with: "")
        return MoneyInput.cents(plain, maximumCents: maximumCents)
    }
}

/// When payment is due, from the server's closed list. Empty means nothing was agreed.
enum CustomerBillingTerms {
    /// billingTermsSchema, in its own order and in the words the web uses.
    static let options: [(value: String, label: String)] = [
        (value: "", label: "Not set"),
        (value: "due_on_receipt", label: "Due on receipt"),
        (value: "net_15", label: "Net 15"),
        (value: "net_30", label: "Net 30"),
        (value: "net_45", label: "Net 45"),
        (value: "net_60", label: "Net 60")
    ]
}

/// "Billing terms" and the choice, in a card.
struct CustomerTermsRow: View {
    @Binding var terms: String

    var body: some View {
        ThorbisSelect(options: CustomerBillingTerms.options, selection: $terms, label: "Billing terms", placeholder: terms.statusLabel)
            .padding(.horizontal, 16).frame(minHeight: 56)
            .accessibilityIdentifier("customer-billing-terms")
    }
}

/// "Tax exempt" with its switch, in a card.
struct CustomerTaxExemptRow: View {
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            Text("Tax exempt").font(Theme.font(16))
                .fixedSize(horizontal: false, vertical: true)
        }
        .tint(Theme.brand)
        .padding(.horizontal, 16).frame(minHeight: 56)
        .accessibilityIdentifier("customer-tax-exempt")
    }
}
