import Foundation

/// Mirrors the server's customer projection, sales tax last; invalid inputs never expose hidden lines.
func customerEstimateProjection(_ lines: [FieldLine], currency: String) -> [FieldLine]? {
    guard CustomerDocumentAmounts(lines: lines, currency: currency) != nil else { return nil }
    let hidden = lines.filter { $0.showToCustomer == false }
    guard let first = hidden.first else { return lines }
    guard let total = paperLinesTotal(hidden) else { return nil }
    let shown = lines.filter { $0.showToCustomer != false }
    return shown.filter { $0.tax == nil }
        + [FieldLine(id: first.id, description: "Materials", quantity: 1,
                     unitPrice: FieldMoney(amount: total, currency: currency), source: nil)]
        + shown.filter { $0.tax != nil }
}

/// Customer-visible estimate lines and their consistent breakdown.
struct CustomerEstimateDisplay {
    let lines: [FieldLine]
    let amounts: CustomerDocumentAmounts
}

/// Derive every displayed amount from the same customer projection, while
/// independently checking it preserves the verified canonical total.
func customerEstimateDisplay(_ lines: [FieldLine], currency: String) -> CustomerEstimateDisplay? {
    guard let canonical = CustomerDocumentAmounts(lines: lines, currency: currency),
          let projected = customerEstimateProjection(lines, currency: currency),
          let visible = CustomerDocumentAmounts(lines: projected, currency: currency),
          visible.total == canonical.total else { return nil }
    return CustomerEstimateDisplay(lines: projected, amounts: visible)
}

/// Display-only breakdown of canonical document lines, using exact minor units.
struct CustomerDocumentAmounts: Equatable {
    /// One of the server's sales tax lines: "Sales tax (8.25%)" and its cents.
    struct Tax: Equatable {
        let label: String
        let amount: Int
    }

    /// Charges before credits and sales tax.
    let subtotal: Int
    let credits: Int
    let taxes: [Tax]
    let total: Int
    let paid: Int
    let due: Int

    init?(lines: [FieldLine], currency: String, amountPaid: Int = 0) {
        guard !currency.isEmpty, amountPaid >= 0 else { return nil }
        var charges = 0
        var adjustments = 0
        var salesTax = 0
        var taxLines: [Tax] = []
        for line in lines {
            guard line.quantity > 0, line.unitPrice.currency == currency else { return nil }
            let (amount, productOverflow) = line.quantity.multipliedReportingOverflow(by: line.unitPrice.amount)
            guard !productOverflow else { return nil }
            if line.tax != nil {
                let (next, overflow) = salesTax.addingReportingOverflow(amount)
                guard !overflow else { return nil }
                salesTax = next
                taxLines.append(Tax(label: line.description, amount: amount))
            } else if amount < 0 {
                let (next, overflow) = adjustments.addingReportingOverflow(amount)
                guard !overflow else { return nil }
                adjustments = next
            } else {
                let (next, overflow) = charges.addingReportingOverflow(amount)
                guard !overflow else { return nil }
                charges = next
            }
        }
        let (beforeTax, creditOverflow) = charges.addingReportingOverflow(adjustments)
        let (final, overflow) = beforeTax.addingReportingOverflow(salesTax)
        guard !creditOverflow, !overflow, final >= 0 else { return nil }
        subtotal = charges
        credits = adjustments
        taxes = taxLines
        total = final
        paid = amountPaid
        due = amountPaid >= final ? 0 : final - amountPaid
    }
}

/// Customer-facing invoice headline; never infers a payment from a zero balance.
struct CustomerInvoiceBalanceSummary: Equatable {
    let title: String
    let amount: Int?

    init(title: String, amount: Int?) { self.title = title; self.amount = amount }

    init(status: String, fresh: Bool, amounts: CustomerDocumentAmounts, historyReconciled: Bool) {
        if !fresh {
            self.init(title: status == "void" ? "Last known status: Void" : "Last known balance",
                      amount: status == "void" ? nil : amounts.due)
        } else if status == "void" {
            self.init(title: "Voided invoice", amount: nil)
        } else if status == "draft" {
            self.init(title: "Draft total", amount: amounts.total)
        } else if amounts.due > 0 {
            self.init(title: "Amount due", amount: amounts.due)
        } else if status == "paid", amounts.paid > 0, historyReconciled {
            self.init(title: "Paid in full", amount: 0)
        } else {
            self.init(title: "No balance due", amount: 0)
        }
    }
}
