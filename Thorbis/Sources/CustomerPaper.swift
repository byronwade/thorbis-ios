import Foundation

/// Who a customer's paper is from and for, its dates in the company's own words, and the two texts a company
/// prints on every paper: its license line and its terms (CP-19, CP-20). The server writes all of it when the
/// paper is issued (CP-21), so the app shows the words as they come and never builds or shortens one.
///
/// Every part is optional. A server that doesn't send one, or sends one this app can't read, leaves it off the
/// screen; it never stops the paper from opening.
struct CustomerPaper: Decodable, Equatable, Sendable {
    struct Detail: Decodable, Equatable, Sendable {
        let label: String
        let value: String

        /// "License 4471", or only the value when the company typed it without a label.
        var words: String { label.isEmpty ? value : "\(label) \(value)" }

        /// A phone number or an email address the customer can press; anything else is only read.
        var url: URL? {
            if value.range(of: #"^[^\s@]+@[^\s@]+$"#, options: .regularExpression) != nil { return URL(string: "mailto:\(value)") }
            guard value.range(of: #"^[0-9\s()+.\-]+$"#, options: .regularExpression) != nil else { return nil }
            let dialable = value.filter { "0123456789+".contains($0) }
            return dialable.count >= 7 ? URL(string: "tel:\(dialable)") : nil
        }
    }

    struct Party: Decodable, Equatable, Sendable {
        let name: String
        var address: [String] = []
        var contact: [Detail] = []
        var licenses: [Detail] = []

        private enum CodingKeys: String, CodingKey { case name, address, contact, licenses }

        init(name: String, address: [String] = [], contact: [Detail] = [], licenses: [Detail] = []) {
            self.name = name
            self.address = address
            self.contact = contact
            self.licenses = licenses
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            self.init(name: (try? values.decodeIfPresent(String.self, forKey: .name)) ?? "",
                      address: (try? values.decodeIfPresent([String].self, forKey: .address)) ?? [],
                      contact: (try? values.decodeIfPresent([Detail].self, forKey: .contact)) ?? [],
                      licenses: (try? values.decodeIfPresent([Detail].self, forKey: .licenses)) ?? [])
        }

        /// The license and legal line, word for word with the line breaks it was typed with.
        var licenseText: String? { CustomerPaper.typed(licenses.map(\.words).joined(separator: "\n")) }
    }

    var reference: String? = nil
    var business: Party? = nil
    var customer: Party? = nil
    var sentOn: String? = nil
    var decidedOn: String? = nil
    var signedBy: String? = nil
    var terms: String? = nil

    private enum CodingKeys: String, CodingKey { case reference, business, customer, sentOn, decidedOn, signedBy, terms }

    init(reference: String? = nil, business: Party? = nil, customer: Party? = nil, sentOn: String? = nil,
         decidedOn: String? = nil, signedBy: String? = nil, terms: String? = nil) {
        self.reference = reference
        self.business = business
        self.customer = customer
        self.sentOn = sentOn
        self.decidedOn = decidedOn
        self.signedBy = signedBy
        self.terms = terms
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) -> String? { Self.typed(try? values.decodeIfPresent(String.self, forKey: key)) }
        self.init(reference: text(.reference),
                  business: try? values.decodeIfPresent(Party.self, forKey: .business),
                  customer: try? values.decodeIfPresent(Party.self, forKey: .customer),
                  sentOn: text(.sentOn),
                  decidedOn: text(.decidedOn),
                  signedBy: text(.signedBy),
                  terms: text(.terms))
    }

    /// A text as it was typed, or nil when there are no words in it, so an empty one leaves no heading and no gap.
    static func typed(_ text: String?) -> String? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    /// "Estimate for Dana Reyes · 12 Elm St, Austin, TX 78701", or nil when the paper names nobody.
    func forWords(_ kind: String) -> String? {
        let place = (customer?.address ?? []).joined(separator: ", ")
        let name = customer?.name ?? ""
        let parts = [name.isEmpty ? "" : "\(kind) for \(name)", place].filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }

    /// "Sent December 26, 2026 · EST-1042-R2".
    var sentWords: String? {
        let parts = [sentOn.map { "Sent \($0)" }, reference].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }
}
