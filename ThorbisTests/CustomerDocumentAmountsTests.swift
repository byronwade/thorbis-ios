import XCTest
@testable import Thorbis

final class CustomerDocumentAmountsTests: XCTestCase {
    func testCustomerEstimateProjectionHidesMaterialsAndFailsClosedOnInvalidValues() throws {
        let work = FieldLine(id: "work", description: "Service", quantity: 1, unitPrice: .init(amount: 14000, currency: "USD"), source: nil)
        var material = FieldLine(id: "material", description: "Private material detail", quantity: 1, unitPrice: .init(amount: 5000, currency: "USD"), source: nil)
        material.showToCustomer = false
        let result = try XCTUnwrap(customerEstimateProjection([work, material], currency: "USD"))
        XCTAssertEqual(result.map(\.description), ["Service", "Materials"])
        XCTAssertEqual(result.last?.unitPrice.amount, 5000)
        XCTAssertEqual(CustomerDocumentAmounts(lines: result, currency: "USD")?.total, 19000)
        let charge = FieldLine(id: "hidden-charge", description: "Hidden charge", quantity: 1, unitPrice: .init(amount: 7000, currency: "USD"), source: nil, showToCustomer: false)
        let credit = FieldLine(id: "hidden-credit", description: "Hidden credit", quantity: 1, unitPrice: .init(amount: -2000, currency: "USD"), source: nil, showToCustomer: false)
        let net = try XCTUnwrap(customerEstimateProjection([work, charge, credit], currency: "USD"))
        XCTAssertEqual(net.map(\.description), ["Service", "Materials"])
        XCTAssertEqual(net.last?.unitPrice.amount, 5000)
        XCTAssertEqual(CustomerDocumentAmounts(lines: [work, charge, credit], currency: "USD")?.credits, -2000)
        XCTAssertEqual(CustomerDocumentAmounts(lines: net, currency: "USD")?.total, 19000)
        material = FieldLine(id: "bad", description: "Secret", quantity: 2, unitPrice: .init(amount: .max, currency: "USD"), source: nil, showToCustomer: false)
        XCTAssertNil(customerEstimateProjection([work, material], currency: "USD"))
        material = FieldLine(id: "bad", description: "Secret", quantity: 1, unitPrice: .init(amount: 1, currency: "EUR"), source: nil, showToCustomer: false)
        XCTAssertNil(customerEstimateProjection([work, material], currency: "USD"))
    }
    private func line(_ id: String, quantity: Int = 1, amount: Int, currency: String = "USD") -> FieldLine {
        FieldLine(id: id, description: id, quantity: quantity, unitPrice: .init(amount: amount, currency: currency), source: nil)
    }

    @MainActor
    func testWorkspaceDueKeepsCurrencyAndDoesNotNetSeparateInvoices() throws {
        func invoice(_ id: String, _ currency: String, _ amount: Int, paid: Int = 0, status: String = "issued",
                     credit: Int = 0) -> InvoiceRecord {
            let lines = [line("Work", amount: amount, currency: currency)] +
                (credit == 0 ? [] : [line("Credit", amount: credit, currency: currency)])
            return InvoiceRecord(id: id, organizationId: "o", customerId: "c", jobId: "j", createdByUserId: "u",
                                 locationId: nil, scheduleId: nil, origin: "job_completion", sourceOperationKey: id,
                                 sourceEstimateId: nil, sourceEstimateRevisionNumber: nil, manualPhysicalServiceEvidence: nil,
                                 status: status, lines: lines, linesRevision: 1, amountPaid: paid, currency: currency,
                                 issuedAt: nil, paidAt: nil, voidedAt: nil, createdAt: "2026-12-31", updatedAt: "2026-12-31")
        }
        let partial = invoice("1", "EUR", 15000, paid: 2400, credit: -1000)
        let overpaid = invoice("2", "EUR", 5000, paid: 5100)
        let draft = invoice("3", "USD", 9999, status: "draft")
        let due = try XCTUnwrap(InvoiceBalance.due([partial, overpaid, draft]))
        XCTAssertEqual(due, FieldMoney(amount: 11600, currency: "EUR"))
        XCTAssertEqual(PlaceCount.due(due.amount, currency: due.currency),
                       PlaceCount(text: compactMoney(11600, currency: "EUR"), spoken: "\(money(11600, currency: "EUR")) due"))
        XCTAssertEqual(InvoiceBalance.due([overpaid]), FieldMoney(amount: 0, currency: "EUR"))
        XCTAssertNil(InvoiceBalance.due([partial, invoice("4", "USD", 500)]))
        XCTAssertNil(InvoiceBalance.due([partial, invoice("5", "EUR", 500, paid: -1)]))
        XCTAssertNil(InvoiceBalance.due([partial, invoice("6", "EUR", Int.max)]))
    }

    @MainActor
    func testCustomerInvoiceOverviewUsesOnlyFreshVerifiedAmounts() {
        func row(_ total: Int, paid: Int, currency: String = "USD", fresh: Bool = true) -> JobDocumentRow {
            let invoice = InvoiceRecord(id: "inv", organizationId: "o", customerId: "c", jobId: "j", createdByUserId: "u",
                                        locationId: nil, scheduleId: nil, origin: "job_completion", sourceOperationKey: "k",
                                        sourceEstimateId: nil, sourceEstimateRevisionNumber: nil, manualPhysicalServiceEvidence: nil,
                                        status: "issued", lines: [line("Work", amount: total, currency: currency)], linesRevision: 1,
                                        amountPaid: paid, currency: "USD", issuedAt: nil, paidAt: nil, voidedAt: nil,
                                        createdAt: "2026-12-31T00:00:00Z", updatedAt: "2026-12-31T00:00:00Z")
            return JobDocumentRow(invoice: invoice, fresh: fresh, customerFacing: true)
        }
        let partial = row(25_000, paid: 10_000)
        XCTAssertEqual(partial.invoiceWord, "Partly paid")
        XCTAssertEqual(partial.detail, "\(money(15_000, currency: "USD"))\u{00A0}due")
        XCTAssertEqual(partial.amount, money(25_000, currency: "USD"))
        let invalid = row(25_000, paid: 10_000, currency: "EUR")
        XCTAssertEqual(invalid.invoiceWord, "Issued")
        XCTAssertNil(invalid.amount)
        XCTAssertEqual(invalid.detail, "Amount needs verification")
        let stale = row(25_000, paid: 10_000, fresh: false)
        XCTAssertEqual(stale.invoiceWord, "Needs refresh")
        XCTAssertNil(stale.detail)
        XCTAssertNil(stale.amount)
        XCTAssertEqual(row(0, paid: 0).invoiceWord, "No balance due")
        XCTAssertEqual(row(25_000, paid: 25_000).invoiceWord, "No balance due")
        XCTAssertEqual(row(25_000, paid: 0).invoiceWord, "Balance due")
        XCTAssertNil(row(25_000, paid: 0).invoiceOverviewDetail)
        XCTAssertNil(row(0, paid: 0).invoiceOverviewDetail)
        XCTAssertEqual(partial.invoiceOverviewDetail, partial.detail)
        XCTAssertEqual(invalid.invoiceOverviewDetail, invalid.detail)
    }

    func testDiscountsRemainSeparateFromChargesAndReduceTheActualBalance() throws {
        let amounts = try XCTUnwrap(CustomerDocumentAmounts(lines: [line("Repair", quantity: 2, amount: 12500), line("Member discount", amount: -2500)], currency: "USD", amountPaid: 10000))
        XCTAssertEqual(amounts.subtotal, 25000)
        XCTAssertEqual(amounts.credits, -2500)
        XCTAssertEqual(amounts.total, 22500)
        XCTAssertEqual(amounts.paid, 10000)
        XCTAssertEqual(amounts.due, 12500)
    }

    func testEstimateBreakdownUsesOnlyCustomerVisibleLines() throws {
        let work = line("Service", amount: 5000)
        let hiddenCharge = FieldLine(id: "hidden-charge", description: "Internal material", quantity: 1, unitPrice: .init(amount: 10000, currency: "USD"), source: nil, showToCustomer: false)
        let hiddenCredit = FieldLine(id: "hidden-credit", description: "Internal credit", quantity: 1, unitPrice: .init(amount: -2000, currency: "USD"), source: nil, showToCustomer: false)
        let display = try XCTUnwrap(customerEstimateDisplay([work, hiddenCharge, hiddenCredit], currency: "USD"))
        XCTAssertEqual(display.lines.map(\.description), ["Service", "Materials"])
        XCTAssertEqual(display.amounts.subtotal, 13000)
        XCTAssertEqual(display.amounts.credits, 0)
        XCTAssertEqual(display.amounts.total, 13000)
        XCTAssertEqual(customerAmountRows(display.amounts, currency: "USD", invoice: false).map(\.label), ["Total"])
    }

    func testVisibleDiscountStaysExplicitWithHiddenAdjustments() throws {
        let work = line("Service", amount: 5000)
        let visibleCredit = line("Courtesy discount", amount: -3000)
        let hiddenCharge = FieldLine(id: "hidden-charge", description: "Internal material", quantity: 1, unitPrice: .init(amount: 10000, currency: "USD"), source: nil, showToCustomer: false)
        let hiddenCredit = FieldLine(id: "hidden-credit", description: "Internal credit", quantity: 1, unitPrice: .init(amount: -2000, currency: "USD"), source: nil, showToCustomer: false)
        let display = try XCTUnwrap(customerEstimateDisplay([work, visibleCredit, hiddenCharge, hiddenCredit], currency: "USD"))
        XCTAssertEqual(display.lines.map(\.description), ["Service", "Courtesy discount", "Materials"])
        XCTAssertEqual(display.amounts.subtotal, 13000)
        XCTAssertEqual(display.amounts.credits, -3000)
        XCTAssertEqual(display.amounts.total, 10000)
        XCTAssertEqual(customerAmountRows(display.amounts, currency: "USD", invoice: false, totalLabel: "Option total").map(\.label),
                       ["Subtotal", "Discounts and credits", "Option total"])
    }

    func testEstimateDisplayRejectsUnverifiableAmounts() {
        XCTAssertNil(customerEstimateDisplay([line("Overflow", quantity: 2, amount: .max)], currency: "USD"))
        XCTAssertNil(customerEstimateDisplay([line("Wrong currency", amount: 100, currency: "EUR")], currency: "USD"))
        XCTAssertNil(customerEstimateDisplay([line("Negative total", amount: -100)], currency: "USD"))
    }

    func testInvoiceHeadlineRespectsDraftPaymentEvidenceAndStaleness() throws {
        let zero = try XCTUnwrap(CustomerDocumentAmounts(lines: [], currency: "USD"))
        let unpaid = try XCTUnwrap(CustomerDocumentAmounts(lines: [line("Work", amount: 10000)], currency: "USD"))
        let partial = try XCTUnwrap(CustomerDocumentAmounts(lines: [line("Work", amount: 10000)], currency: "USD", amountPaid: 4000))
        let paid = try XCTUnwrap(CustomerDocumentAmounts(lines: [line("Work", amount: 10000)], currency: "USD", amountPaid: 10000))
        func summary(_ status: String, _ fresh: Bool, _ amounts: CustomerDocumentAmounts, _ reconciled: Bool) -> CustomerInvoiceBalanceSummary {
            .init(status: status, fresh: fresh, amounts: amounts, historyReconciled: reconciled)
        }
        XCTAssertEqual(summary("draft", true, unpaid, false), .init(title: "Draft total", amount: 10000))
        XCTAssertEqual(summary("issued", true, zero, true), .init(title: "No balance due", amount: 0))
        XCTAssertEqual(summary("issued", true, partial, true), .init(title: "Amount due", amount: 6000))
        XCTAssertEqual(summary("paid", true, paid, true), .init(title: "Paid in full", amount: 0))
        XCTAssertEqual(summary("paid", true, paid, false), .init(title: "No balance due", amount: 0))
        XCTAssertEqual(summary("paid", false, paid, true), .init(title: "Last known balance", amount: 0))
        XCTAssertEqual(summary("void", true, unpaid, false), .init(title: "Voided invoice", amount: nil))
        XCTAssertEqual(summary("void", false, unpaid, false), .init(title: "Last known status: Void", amount: nil))
    }

    func testUnverifiableMoneyIsNeverPresentedAsZeroOrACollectableBalance() {
        XCTAssertNil(CustomerDocumentAmounts(lines: [line("Overflow", quantity: 2, amount: .max)], currency: "USD"))
        XCTAssertNil(CustomerDocumentAmounts(lines: [line("Wrong currency", amount: 100, currency: "EUR")], currency: "USD"))
        XCTAssertNil(CustomerDocumentAmounts(lines: [line("Negative total", amount: -100)], currency: "USD"))
        XCTAssertNil(CustomerDocumentAmounts(lines: [line("Service", amount: 100)], currency: "USD", amountPaid: -1))
    }
}
