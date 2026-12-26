import SwiftUI

/// The license line and the terms are never smaller than 17 on a customer's screen (CP-19), also on a phone,
/// where the other quiet words are.
enum CustomerPaperType {
    static let text: CGFloat = 17
}

/// The company at the top of a customer's paper: its name, its license line right under it exactly as typed
/// (CP-19), then where it is and how to reach it. A part the company hasn't saved leaves no gap.
struct CustomerPaperCompany: View {
    let business: CustomerPaper.Party
    /// Whether the phone number and the email can be pressed: on the customer's own device, not on a technician's.
    var reachable = false
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        let type = CustomerType(sizeClass)
        VStack(alignment: .leading, spacing: 6) {
            if !business.name.isEmpty {
                Text(business.name)
                    .font(Theme.customerFont(max(type.body, CustomerPaperType.text), weight: .semibold)).foregroundStyle(Theme.foreground)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            if let license = business.licenseText {
                CustomerPaperLicense(text: license)
            }
            if !business.address.isEmpty {
                Text(business.address.joined(separator: ", "))
                    .font(Theme.customerFont(type.small)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(business.contact.enumerated()), id: \.offset) { _, contact in
                if reachable, let url = contact.url {
                    Link(destination: url) {
                        Text(contact.value)
                            .font(Theme.customerFont(type.small, weight: .medium)).foregroundStyle(Theme.brand)
                            .frame(minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(contact.words)
                } else {
                    Text(contact.value)
                        .font(Theme.customerFont(type.small)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(contact.words)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

/// The license and legal line, whole and with its own line breaks (CP-19).
struct CustomerPaperLicense: View {
    let text: String
    /// Under a company name that stands in the middle.
    var centered = false

    var body: some View {
        Text(text)
            .font(Theme.customerFont(CustomerPaperType.text)).foregroundStyle(Theme.foreground)
            .multilineTextAlignment(centered ? .center : .leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
            .accessibilityIdentifier("customer-paper-license")
    }
}

/// The company's name over its license line, for a screen the technician holds: nobody calls the office from it.
/// Without a license line the screens stay as they are.
struct CustomerPaperLicenseTop: View {
    let paper: CustomerPaper?
    /// The company this phone works for, when the paper leaves its name out.
    var companyName: String? = nil

    var body: some View {
        if let business = paper?.business, business.licenseText != nil {
            CustomerPaperCompany(business: .init(name: business.name.isEmpty ? companyName ?? "" : business.name, licenses: business.licenses))
                .padding(.horizontal, 4)
        }
    }
}

/// The company's terms in full, above the button that approves or signs and never behind a link (CP-20).
struct CustomerPaperTerms: View {
    let terms: String
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        let type = CustomerType(sizeClass)
        VStack(alignment: .leading, spacing: 8) {
            Text("Terms")
                .font(Theme.customerFont(type.heading, weight: .medium)).foregroundStyle(Theme.foreground)
                .accessibilityAddTraits(.isHeader)
            Text(terms)
                .font(Theme.customerFont(CustomerPaperType.text)).foregroundStyle(Theme.foreground)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("customer-paper-terms")
    }
}
