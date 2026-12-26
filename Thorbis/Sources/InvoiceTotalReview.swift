import Foundation

/// One decision about exactly these lines, prices, invoice and revision. Closing the card
/// discards the decision. A new edit or reload cannot reuse its amount.
struct InvoiceTotalReview: Identifiable {
    enum Step { case saveRefused, issueRefused, saved, issued }

    let id = UUID()
    let editor: InvoiceLineEditorState
    let issuing: Bool
    let step: Step
    let reviewed: Int
    let calculated: Int

    var needsConfirmation: Bool {
        switch step {
        case .saveRefused, .issueRefused: true
        case .saved: issuing
        case .issued: false
        }
    }

    var message: String {
        let previous = money(reviewed, currency: editor.invoice.currency)
        let updated = money(calculated, currency: editor.invoice.currency)
        let first = "You reviewed \(previous)."
        switch step {
        case .saveRefused:
            return "\(first) The new total is \(updated). Your changes haven’t been saved."
        case .issueRefused:
            return "\(first) The current total is \(updated). Check the amount before continuing."
        case .saved where editor.invoice.status == "draft":
            return "\(first) The saved draft totals \(updated). The invoice hasn’t been issued."
        case .saved:
            return "\(first) The saved invoice now totals \(updated)."
        case .issued:
            return "\(first) The invoice was issued for \(updated). Check it before taking payment."
        }
    }

    var actionTitle: String {
        let amount = money(calculated, currency: editor.invoice.currency)
        return issuing ? "Issue for \(amount)" : "Save for \(amount)"
    }

    static func valid(_ amount: Int) -> Bool { (0...9_007_199_254_740_991).contains(amount) }
}

extension Problem {
    func changedInvoiceTotal(from reviewed: Int) -> Int? {
        guard status == 409, code == "invoice_total_changed", let amount = calculatedTotalAmount,
              InvoiceTotalReview.valid(amount), amount != reviewed else { return nil }
        return amount
    }
}

extension InvoiceLineEditorState {
    /// A changed total ends this attempt. Only a new, confirmed tap can resume it.
    /// A successful save replaces the editor immediately, even if issuing later fails.
    @MainActor
    func submit(issuing: Bool, api: APIClient, accepting review: InvoiceTotalReview? = nil,
                mayIssue: () -> Bool = { true },
                didSave: (InvoiceLineEditorState) -> Void) async throws -> InvoiceTotalReview? {
        if let review {
            guard review.needsConfirmation, review.issuing == issuing, review.editor == self else {
                throw InvoiceLineEditorError.reviewExpired
            }
        }
        guard !issuing || invoice.status == "draft" else { throw InvoiceLineEditorError.notDraft }
        let replacing = review.map { $0.step == .saveRefused } ?? hasChanges
        let expected = review?.calculated ?? total
        let request = replacing ? try makeRequest(expectedTotalAmount: expected) : nil
        guard let expected, InvoiceTotalReview.valid(expected) else { throw InvoiceLineEditorError.invalidTotal }
        var current = self
        if let request {
            let saved: InvoiceRecord
            do {
                saved = try await api.replaceFieldInvoiceLines(invoice.id, request: request)
            } catch let problem as Problem {
                guard let amount = problem.changedInvoiceTotal(from: expected) else { throw problem }
                return InvoiceTotalReview(editor: self, issuing: issuing, step: .saveRefused,
                                          reviewed: expected, calculated: amount)
            }
            let actual = try checkedTotal(saved)
            guard (invoice.status == "draft") == (saved.status == "draft") else {
                throw InvoiceLineEditorError.unexpectedInvoice
            }
            current = InvoiceLineEditorState(invoice: saved, revisable: revisable)
            didSave(current)
            // Older servers ignore the expected total. Compare the returned money before
            // issuing, using the actual tax lines rather than a second local tax estimate.
            if actual != expected {
                return InvoiceTotalReview(editor: current, issuing: issuing, step: .saved,
                                          reviewed: expected, calculated: actual)
            }
        }
        guard issuing else { return nil }
        guard mayIssue(), !Task.isCancelled else { throw InvoiceLineEditorError.reviewExpired }
        if request == nil, review?.step != .issueRefused {
            let actual = try checkedTotal(current.invoice)
            if actual != expected {
                return InvoiceTotalReview(editor: current, issuing: true, step: .saved,
                                          reviewed: expected, calculated: actual)
            }
        }
        let issued: InvoiceRecord
        do {
            issued = try await api.issueFieldInvoice(invoice.id, expectedLinesRevision: current.invoice.linesRevision,
                                                    expectedTotalAmount: expected)
        } catch let problem as Problem {
            guard let amount = problem.changedInvoiceTotal(from: expected) else { throw problem }
            return InvoiceTotalReview(editor: current, issuing: true, step: .issueRefused,
                                      reviewed: expected, calculated: amount)
        }
        guard issued.status == "issued" || issued.status == "paid" else {
            throw InvoiceLineEditorError.unexpectedInvoice
        }
        let actual = try current.checkedTotal(issued)
        let final = InvoiceLineEditorState(invoice: issued, revisable: revisable)
        didSave(final)
        guard actual != expected else { return nil }
        return InvoiceTotalReview(editor: final, issuing: true, step: .issued, reviewed: expected, calculated: actual)
    }

    private func checkedTotal(_ saved: InvoiceRecord) throws -> Int {
        guard saved.id == invoice.id, saved.organizationId == invoice.organizationId,
              saved.customerId == invoice.customerId, saved.jobId == invoice.jobId,
              saved.currency == invoice.currency, saved.linesRevision >= invoice.linesRevision,
              !saved.lines.isEmpty,
              let amount = CustomerDocumentAmounts(lines: saved.lines, currency: saved.currency,
                                                   amountPaid: saved.amountPaid)?.total,
              InvoiceTotalReview.valid(amount) else { throw InvoiceLineEditorError.unexpectedInvoice }
        return amount
    }
}
