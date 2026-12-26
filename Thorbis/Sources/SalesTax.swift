import Foundation

// Sales tax on estimates and invoices.
//
// The server owns it: it adds one line, last, worked out from the lines above it and marked with
// `tax`. Every total that adds up lines is therefore already right. What the app must not do is
// treat that line as something a person wrote: it is never sent back, never edited, never counted
// as an item, and a discount is measured without it. A server without sales tax never marks a line,
// so nothing here shows.

extension FieldLine {
    /// The server's own sales tax line.
    var isSalesTax: Bool { tax != nil }
}

extension Array where Element == FieldLine {
    /// What a person wrote or billed: every line but the server's sales tax.
    var charges: [FieldLine] { filter { !$0.isSalesTax } }
    /// The server's sales tax. One line, or one for each rate on a bill for several signed estimates.
    var salesTaxLines: [FieldLine] { filter(\.isSalesTax) }

    /// "3 items", without the sales tax line.
    var itemCountText: String {
        let count = charges.count
        return "\(count) \(count == 1 ? "item" : "items")"
    }
}

/// The server's own arithmetic (`packages/validation/src/sales-tax.ts`), for the amount shown while
/// lines are being changed. The saved line always replaces it.
enum SalesTax {
    /// 8.25% as 8250, or nil when it is not a rate that is charged.
    static func rateMilli(_ percent: Double) -> Int? {
        guard percent.isFinite, percent > 0, percent <= 30 else { return nil }
        let milli = Int((percent * 1000).rounded())
        guard abs(percent * 1000 - Double(milli)) <= 1e-6, milli > 0 else { return nil }
        return milli
    }

    /// Whole cents, half a cent rounding up.
    static func amount(taxable: Int, ratePercent: Double) -> Int {
        guard taxable > 0, let milli = rateMilli(ratePercent) else { return 0 }
        // Split first, so a very large amount cannot overflow. The result is the same.
        let whole = taxable / 100_000, rest = taxable % 100_000
        let (large, overflow) = whole.multipliedReportingOverflow(by: milli)
        guard !overflow else { return 0 }
        return large + (rest * milli * 2 + 100_000) / 200_000
    }

    /// What the rate is applied to: every taxable line with discounts taken off, never below zero.
    /// Nil when the lines are too large to add up.
    static func taxableAmount(_ lines: [FieldLine]) -> Int? {
        taxableAmount(lines.charges.map { (cents: $0.unitPrice.amount, quantity: $0.quantity, taxable: $0.taxable != false) })
    }

    static func taxableAmount(_ lines: [(cents: Int, quantity: Int, taxable: Bool)]) -> Int? {
        var sum = 0
        for line in lines where line.taxable {
            let (amount, overflow) = line.cents.multipliedReportingOverflow(by: line.quantity)
            let (next, overflowSum) = sum.addingReportingOverflow(amount)
            guard !overflow, !overflowSum else { return nil }
            sum = next
        }
        return Swift.max(0, sum)
    }

    /// The rate the server will most likely use again: the one behind the largest saved tax line.
    static func ratePercent(_ lines: [FieldLine]) -> Double? {
        lines.compactMap(\.tax).max { $0.taxableAmount < $1.taxableAmount }?.ratePercent
    }

    /// The locked rows under lines that are being edited: the saved ones while the taxable amount is
    /// what it was, else one worked out here at the saved rate until the server answers.
    ///
    /// - Parameters:
    ///   - saved: the document's saved lines, tax included.
    ///   - taxable: what the edited lines come to now; nil while a price or quantity is unfinished.
    ///   - fallbackRate: the rate on another part of the same document, for a part that is new.
    static func rows(saved: [FieldLine], taxable: Int?, fallbackRate: Double? = nil) -> [SalesTaxRow] {
        let savedTax = saved.salesTaxLines
        if let taxable, taxable == taxableAmount(saved) {
            return savedTax.compactMap { line in
                guard let tax = line.tax else { return nil }
                return SalesTaxRow(id: line.id, label: line.description, ratePercent: tax.ratePercent,
                                   cents: paperLinesTotal([line]), isSaved: true)
            }
        }
        guard let rate = ratePercent(savedTax) ?? fallbackRate, rateMilli(rate) != nil else { return [] }
        let cents = taxable.map { amount(taxable: $0, ratePercent: rate) }
        guard cents != 0 else { return [] }
        return [SalesTaxRow(id: "sales-tax", label: label(rate), ratePercent: rate, cents: cents, isSaved: false)]
    }

    /// "Sales tax (8.25%)", the server's own words for the line.
    static func label(_ ratePercent: Double) -> String {
        let milli = Int((ratePercent * 1000).rounded())
        var digits = String(milli % 1000)
        digits = String(repeating: "0", count: Swift.max(0, 3 - digits.count)) + digits
        while digits.hasSuffix("0") { digits.removeLast() }
        return "Sales tax (\(milli / 1000)\(digits.isEmpty ? "" : "." + digits)%)"
    }

    /// The lines' total with their tax, or nil while either is not known.
    static func total(_ subtotal: Int?, _ rows: [SalesTaxRow]) -> Int? {
        guard var sum = subtotal else { return nil }
        for row in rows {
            guard let cents = row.cents else { return nil }
            let (next, overflow) = sum.addingReportingOverflow(cents)
            guard !overflow else { return nil }
            sum = next
        }
        return sum
    }

    static let reworkedNote = "Worked out again when you save."
}

/// One sales tax row under lines that can be edited. It is shown, never edited.
struct SalesTaxRow: Equatable, Identifiable {
    let id: String
    let label: String
    let ratePercent: Double
    /// Nil while a line above it has no finished price.
    let cents: Int?
    /// The server's own amount. False once the lines changed and the amount is only expected.
    let isSaved: Bool
}

/// Whether this company's papers carry sales tax, learned from the ones this phone has read. A new
/// estimate has no tax line until the server answers, so this is what lets it say one is coming; a
/// server without sales tax never marks a line, and nothing is said.
enum SalesTaxSeen {
    private static let key = "thorbis.salesTax.companies"

    static func note(_ lines: [FieldLine], companyID: String, defaults: UserDefaults = .standard) {
        guard !companyID.isEmpty, lines.contains(where: \.isSalesTax), !charged(by: companyID, defaults: defaults) else { return }
        defaults.set((defaults.stringArray(forKey: key) ?? []) + [companyID], forKey: key)
    }

    static func charged(by companyID: String?, defaults: UserDefaults = .standard) -> Bool {
        guard let companyID else { return false }
        return defaults.stringArray(forKey: key)?.contains(companyID) == true
    }

    static let newDocumentNote = "Sales tax is added when you save, if you charge it."
}
