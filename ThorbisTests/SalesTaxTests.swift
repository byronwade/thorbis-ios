import XCTest
@testable import Thorbis

/// The server adds one sales tax line, last, marked with `tax`. The app shows it and never treats it
/// as something a person wrote.
final class SalesTaxTests: XCTestCase {
    private static let manual = #"{"kind":"manual"}"#

    private func line(_ id: Int, _ description: String, _ cents: Int, quantity: Int = 1, extra: String = "") -> String {
        #"{"id":"00000000-0000-4000-8000-\#(String(format: "%012d", id))","description":"\#(description)","quantity":\#(quantity),"unitPrice":{"amount":\#(cents),"currency":"USD"},"source":\#(Self.manual)\#(extra)}"#
    }

    private func taxLine(_ id: Int = 99, rate: String = "8.25", taxable: Int, amount: Int) -> String {
        line(id, "Sales tax (\(rate)%)", amount, extra: #","tax":{"ratePercent":\#(rate),"taxableAmount":\#(taxable)}"#)
    }

    private func lines(_ json: [String]) throws -> [FieldLine] {
        try JSONDecoder().decode([FieldLine].self, from: Data("[\(json.joined(separator: ","))]".utf8))
    }

    private func estimate(_ json: [String], options: String? = nil, status: String = "draft") throws -> EstimateRecord {
        let text = #"{"id":"00000000-0000-4000-8000-000000000008","organizationId":"00000000-0000-4000-8000-000000000002","customerId":"00000000-0000-4000-8000-000000000003","createdByUserId":"00000000-0000-4000-8000-000000000004","status":"\#(status)","currentRevisionNumber":2,"title":"Repair","lines":[\#(json.joined(separator: ","))]\#(options.map { ",\"options\":\($0)" } ?? ""),"createdAt":"2026-12-20T12:00:00Z","updatedAt":"2026-12-20T12:00:00Z"}"#
        return try JSONDecoder().decode(EstimateRecord.self, from: Data(text.utf8))
    }

    private func invoice(_ json: [String], status: String = "draft") throws -> InvoiceRecord {
        let text = #"{"id":"00000000-0000-4000-8000-00000000000a","organizationId":"00000000-0000-4000-8000-000000000002","customerId":"00000000-0000-4000-8000-000000000003","createdByUserId":"00000000-0000-4000-8000-000000000004","origin":"manual","sourceOperationKey":"test","status":"\#(status)","linesRevision":3,"amountPaid":0,"currency":"USD","lines":[\#(json.joined(separator: ","))],"createdAt":"2026-12-20T12:00:00Z","updatedAt":"2026-12-20T12:00:00Z"}"#
        return try JSONDecoder().decode(InvoiceRecord.self, from: Data(text.utf8))
    }

    private func sent(_ lines: some Encodable) throws -> [[String: Any]] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(lines)) as? [[String: Any]])
    }

    // MARK: Reading

    func testALineCarriesItsTaxAndWhetherItIsTaxed() throws {
        let read = try lines([line(1, "Repair", 31_800), line(2, "Permit", 5_000, extra: #","taxable":false"#),
                              taxLine(taxable: 31_800, amount: 2_624)])
        XCTAssertNil(read[0].taxable)
        XCTAssertEqual(read[1].taxable, false)
        XCTAssertEqual(read[2].tax, FieldLineTax(ratePercent: 8.25, taxableAmount: 31_800))
        XCTAssertEqual(read.charges.map(\.description), ["Repair", "Permit"])
        XCTAssertEqual(read.salesTaxLines.map(\.description), ["Sales tax (8.25%)"])
        XCTAssertEqual(read.itemCountText, "2 items")
        XCTAssertEqual(paperLinesTotal(read), 39_424)
    }

    func testAnOlderServersLinesReadAsBefore() throws {
        let read = try lines([line(1, "Repair", 31_800)])
        XCTAssertEqual(read.charges, read)
        XCTAssertTrue(read.salesTaxLines.isEmpty)
        XCTAssertEqual(read.itemCountText, "1 item")
        XCTAssertEqual(SalesTax.rows(saved: read, taxable: 99_999), [])
    }

    func testANewEstimateSaysTaxIsComingOnlyOnceThisCompanysPapersHadIt() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "SalesTaxTests"))
        defaults.removePersistentDomain(forName: "SalesTaxTests")
        defer { defaults.removePersistentDomain(forName: "SalesTaxTests") }
        SalesTaxSeen.note(try lines([line(1, "Repair", 31_800)]), companyID: "one", defaults: defaults)
        XCTAssertFalse(SalesTaxSeen.charged(by: "one", defaults: defaults))
        SalesTaxSeen.note(try lines([line(1, "Repair", 31_800), taxLine(taxable: 31_800, amount: 2_624)]), companyID: "one", defaults: defaults)
        XCTAssertTrue(SalesTaxSeen.charged(by: "one", defaults: defaults))
        XCTAssertFalse(SalesTaxSeen.charged(by: "two", defaults: defaults))
        XCTAssertFalse(SalesTaxSeen.charged(by: nil, defaults: defaults))
    }

    // MARK: Arithmetic, the server's

    func testTaxRoundsHalfACentUp() {
        XCTAssertEqual(SalesTax.amount(taxable: 31_800, ratePercent: 8.25), 2_624) // 2623.5
        XCTAssertEqual(SalesTax.amount(taxable: 100, ratePercent: 8.25), 8)        // 8.25
        XCTAssertEqual(SalesTax.amount(taxable: 1_000, ratePercent: 6.05), 61)     // 60.5
        XCTAssertEqual(SalesTax.amount(taxable: 12_345, ratePercent: 7.375), 910)  // 910.44
        XCTAssertEqual(SalesTax.amount(taxable: 0, ratePercent: 8.25), 0)
        XCTAssertEqual(SalesTax.amount(taxable: -500, ratePercent: 8.25), 0)
        XCTAssertEqual(SalesTax.amount(taxable: 1_000, ratePercent: 31), 0)
        XCTAssertEqual(SalesTax.amount(taxable: 1_000, ratePercent: 8.2512), 0)
        XCTAssertEqual(SalesTax.amount(taxable: 5_000_000_000_000_000, ratePercent: 30), 1_500_000_000_000_000)
    }

    func testDiscountsComeOffFirstAndUntaxedLinesDoNotCount() throws {
        let read = try lines([line(1, "Repair", 10_000, quantity: 2), line(2, "Permit", 5_000, extra: #","taxable":false"#),
                              line(3, "Discount", -2_000), taxLine(taxable: 18_400, amount: 1_518)])
        XCTAssertEqual(SalesTax.taxableAmount(read), 18_400)
        XCTAssertEqual(SalesTax.taxableAmount(try lines([line(1, "Repair", 20_000), line(2, "Discount", -2_000)])), 18_000)
        XCTAssertEqual(SalesTax.taxableAmount(try lines([line(1, "Credit", -2_000)])), 0)
    }

    func testAWholeJobCreditReducesTaxableWorkInProportionAndRoundsAHalfCentUp() {
        XCTAssertEqual(SalesTax.taxableAmount([(10_000, 1, true), (10_000, 1, false), (-2_000, 1, true)]), 9_000)
        XCTAssertEqual(SalesTax.taxableAmount([(1, 1, true), (1, 1, false), (-1, 1, true)]), 0)
        XCTAssertEqual(SalesTax.taxableAmount([(1, 1, true), (2, 1, false), (-1, 1, true)]), 1)
        XCTAssertEqual(SalesTax.taxableAmount([(100, 1, true), (100, 1, false), (-40, 1, false), (-16, 1, true)]), 90)
        XCTAssertEqual(SalesTax.taxableAmount([(100, 1, true), (-20, 1, false)]), 100)
        XCTAssertEqual(SalesTax.taxableAmount([(Int.max - 1, 1, true), (1, 1, false), (-Int.max + 1, 1, true)]), 1)
        XCTAssertNil(SalesTax.taxableAmount([(Int.max, 1, true), (1, 1, false)]))
        XCTAssertNil(SalesTax.taxableAmount([(Int.min, 1, true)]))
    }

    func testAChangedTitleKeepsTheIssuedTaxAndAnOptionDiscountExcludesIt() throws {
        let repair = line(1, "Repair", 10_000)
        let held = taxLine(rate: "10", taxable: 10_000, amount: 999)
        let option = #"{"id":"00000000-0000-4000-8000-000000000041","title":"Repair","description":"","lines":[\#(repair),\#(held)],"totalAmount":10999,"currency":"USD"}"#
        let option2 = #"{"id":"00000000-0000-4000-8000-000000000042","title":"Replace","description":"","lines":[\#(line(2, "Replace", 22_000))],"totalAmount":22000,"currency":"USD"}"#
        var state = EstimateRevisionEditorState(estimate: try estimate([repair, held], options: "[\(option),\(option2)]"))
        state.title = "Renamed repair"
        let id = try XCTUnwrap(state.options.first?.id)
        XCTAssertEqual(state.total(), 10_999)
        XCTAssertEqual(state.salesTax(optionID: id).map(\.cents), [999])
        let old = state
        let preview = try XCTUnwrap(state.options[0].lines.discountPreview("10", percent: true, storesGroups: false))
        XCTAssertEqual(preview.cents, 1_000)
        _ = state.options[0].lines.addCreditLine(EstimateDiscount.words(percent: "10"), cents: preview.cents)
        state.settlePercentDiscounts(after: old)
        XCTAssertEqual(state.total(), 10_999)
        XCTAssertEqual(state.total(optionID: id), 9_900)
        let request = try state.makeRequest(optionsFeatureEnabled: true, canDiscount: true)
        XCTAssertEqual(request.lines.map(\.unitPrice.amount), [10_000])
        XCTAssertEqual(request.options?.first?.lines.map(\.unitPrice.amount), [10_000, -1_000])
    }

    func testTheRateReadsAsTheServerWritesIt() {
        XCTAssertEqual(SalesTax.label(8.25), "Sales tax (8.25%)")
        XCTAssertEqual(SalesTax.label(8), "Sales tax (8%)")
        XCTAssertEqual(SalesTax.label(7.375), "Sales tax (7.375%)")
        XCTAssertEqual(SalesTax.label(6.05), "Sales tax (6.05%)")
    }

    // MARK: A saved estimate against what was sent

    private var submitted: FieldEstimateCreate {
        FieldEstimateCreate(customerId: "00000000-0000-4000-8000-000000000003", title: "Repair", lines: [
            .init(description: "Repair", quantity: 1, unitPrice: .init(amount: 31_800, currency: "USD"), source: .manual, group: "work")
        ])
    }

    func testTheTaxLineIsNotADifferenceFromWhatWasSent() throws {
        let work = line(1, "Repair", 31_800, extra: #","group":"work""#)
        let taxed = try estimate([work, taxLine(taxable: 31_800, amount: 2_624)])
        let plain = try estimate([work])
        XCTAssertTrue(EstimateCreationRecovery.matchesSubmittedTerms(submitted, created: taxed))
        XCTAssertEqual(EstimateCreationRecovery.groupResult(submitted, created: taxed), .preserved)
        // The answer to a create leaves the tax out for this app; the next read has it.
        XCTAssertTrue(EstimateCreationRecovery.matchesSavedEstimate(plain, latest: taxed))
        XCTAssertTrue(EstimateCreationRecovery.matchesSavedEstimate(taxed, latest: taxed))
    }

    func testAnExtraLineThatIsNotTaxIsStillADifference() throws {
        let work = line(1, "Repair", 31_800, extra: #","group":"work""#)
        let extra = try estimate([work, line(2, "Sales tax (8.25%)", 2_624)])
        XCTAssertFalse(EstimateCreationRecovery.matchesSubmittedTerms(submitted, created: extra))
        XCTAssertEqual(EstimateCreationRecovery.groupResult(submitted, created: extra), .conflicting)
        XCTAssertFalse(EstimateCreationRecovery.matchesSavedEstimate(try estimate([work]), latest: extra))
    }

    func testASavedOptionMatchesWithItsTax() throws {
        func option(_ lines: [String], total: Int) -> String {
            #"[{"id":"00000000-0000-4000-8000-000000000010","title":"Good","description":"","lines":[\#(lines.joined(separator: ","))],"totalAmount":\#(total),"currency":"USD"}]"#
        }
        let work = line(1, "Repair", 10_000)
        let plain = try estimate([work], options: option([work], total: 10_000))
        let taxed = try estimate([work], options: option([work, taxLine(taxable: 10_000, amount: 825)], total: 10_825))
        XCTAssertTrue(EstimateCreationRecovery.matchesSavedEstimate(plain, latest: taxed))
        XCTAssertFalse(EstimateCreationRecovery.matchesSavedEstimate(plain, latest: try estimate([work], options: option([work], total: 9_000))))
        XCTAssertFalse(EstimateCreationRecovery.matchesSavedEstimate(plain, latest: try estimate([work])))
    }

    // MARK: Copying

    func testCopyingLeavesTheTaxBehindWithoutSayingSomethingWasLeftOut() throws {
        let taxed = try estimate([line(1, "Repair", 31_800), line(2, "Permit", 5_000, extra: #","taxable":false"#),
                                  taxLine(taxable: 31_800, amount: 2_624)])
        let copied = EstimateCopy.lines(from: taxed)
        XCTAssertEqual(copied.map(\.description), ["Repair", "Permit"])
        XCTAssertEqual(copied.map(\.taxable), [nil, false])
        XCTAssertEqual(EstimateCopy.leftOut(taxed), 0)
        XCTAssertFalse(EstimateCopy.isCopyable(try estimate([taxLine(taxable: 1, amount: 1)])))
    }

    // MARK: Editing an estimate

    func testTheEstimateEditorShowsTheTaxLockedAndNeverSendsIt() throws {
        var state = EstimateRevisionEditorState(estimate: try estimate([
            line(1, "Repair", 31_800), line(2, "Permit", 5_000, extra: #","taxable":false"#), taxLine(taxable: 31_800, amount: 2_624)
        ]))
        XCTAssertEqual(state.lines.map(\.description), ["Repair", "Permit"])
        XCTAssertFalse(state.hasChanges)
        XCTAssertEqual(state.salesTax().map(\.cents), [2_624])
        XCTAssertEqual(state.salesTax().map(\.isSaved), [true])
        XCTAssertEqual(state.total(), 39_424)

        state.lines[0].unitPrice = "100.00"
        XCTAssertTrue(state.hasChanges)
        XCTAssertEqual(state.salesTax().map(\.cents), [825])
        XCTAssertEqual(state.salesTax().map(\.label), ["Sales tax (8.25%)"])
        XCTAssertEqual(state.salesTax().map(\.isSaved), [false])
        XCTAssertEqual(state.total(), 15_825)
        XCTAssertEqual(state.lines.subtotal(), 15_000, "What a percent discount is worked out from")

        let body = try sent(try state.makeRequest(optionsFeatureEnabled: true, canDiscount: true).lines)
        XCTAssertEqual(body.count, 2)
        XCTAssertNil(body[0]["taxable"], "A line that said nothing is sent as before")
        XCTAssertEqual(body[1]["taxable"] as? Bool, false)
        XCTAssertTrue(body.allSatisfy { $0["tax"] == nil })
    }

    func testAnUnfinishedPriceLeavesTheTaxUnknown() throws {
        var state = EstimateRevisionEditorState(estimate: try estimate([line(1, "Repair", 31_800), taxLine(taxable: 31_800, amount: 2_624)]))
        state.lines[0].unitPrice = ""
        XCTAssertEqual(state.salesTax().map(\.cents), [nil])
        XCTAssertNil(state.total())
    }

    func testANewOptionIsTaxedAtTheEstimatesRate() throws {
        var state = EstimateRevisionEditorState(estimate: try estimate([line(1, "Repair", 10_000), taxLine(taxable: 10_000, amount: 825)]))
        let id = try XCTUnwrap(state.addOption(title: "Better", lines: state.lines))
        XCTAssertEqual(state.salesTax(optionID: id).map(\.cents), [825])
        XCTAssertEqual(state.total(optionID: id), 10_825)
        XCTAssertEqual(try state.makeRequest(optionsFeatureEnabled: true, canDiscount: true).options?.first?.lines.count, 1)
    }

    func testAnEstimateWithoutTaxShowsNone() throws {
        var state = EstimateRevisionEditorState(estimate: try estimate([line(1, "Repair", 10_000)]))
        state.lines[0].unitPrice = "50.00"
        XCTAssertEqual(state.salesTax(), [])
        XCTAssertEqual(state.total(), 5_000)
    }

    // MARK: Editing an invoice

    func testTheInvoiceEditorShowsTheTaxLockedAndNeverSendsIt() throws {
        var state = InvoiceLineEditorState(invoice: try invoice([
            line(1, "Repair", 10_000, quantity: 2), line(2, "Permit", 5_000, extra: #","taxable":false"#), taxLine(taxable: 20_000, amount: 1_650)
        ]))
        XCTAssertEqual(state.lines.map(\.description), ["Repair", "Permit"])
        XCTAssertFalse(state.hasChanges)
        XCTAssertFalse(state.needsPriceBookOverrideReason)
        XCTAssertEqual(state.subtotal, 25_000)
        XCTAssertEqual(state.total, 26_650)

        state.lines[0].quantity = "1"
        XCTAssertTrue(state.hasChanges)
        XCTAssertEqual(state.salesTax.map(\.cents), [825])
        XCTAssertEqual(state.total, 15_825)
        let body = try sent(try state.makeRequest().lines)
        XCTAssertEqual(body.count, 2)
        XCTAssertNil(body[0]["taxable"])
        XCTAssertEqual(body[1]["taxable"] as? Bool, false)
        XCTAssertTrue(body.allSatisfy { $0["tax"] == nil })
    }

    func testAnItemThePriceBookSellsUntaxedIsNotTaxedInTheEditor() throws {
        var state = InvoiceLineEditorState(invoice: try invoice([line(1, "Repair", 10_000), taxLine(taxable: 10_000, amount: 825)]))
        try state.addPriceBookItem(PriceBookListItem(id: "11111111-1111-4111-8111-111111111111", description: "Permit", unit: "each", kind: "service",
                                                     taxClassification: "non_taxable", sellPrice: .init(amount: 5_000, currency: "USD"),
                                                     revision: 1, archivedAt: nil))
        XCTAssertEqual(state.total, 15_825)
        // The server knows its own price book, so the app does not tell it.
        XCTAssertNil(try sent(try state.makeRequest().lines)[1]["taxable"])
    }

    func testABillForTwoSignedEstimatesKeepsBothTaxLines() throws {
        let state = InvoiceLineEditorState(invoice: try invoice([
            line(1, "Repair", 10_000), line(2, "Install", 20_000),
            taxLine(98, rate: "8.25", taxable: 10_000, amount: 825), taxLine(99, rate: "6", taxable: 20_000, amount: 1_200)
        ]))
        XCTAssertEqual(state.salesTax.map(\.cents), [825, 1_200])
        XCTAssertEqual(state.total, 32_025)
    }

    // MARK: What the customer reads

    func testTheCustomerReadsTheTaxAboveTheTotalAndNotAsAnItem() throws {
        let read = try lines([line(1, "Repair", 10_000), line(2, "Fittings", 2_000, extra: #","showToCustomer":false"#),
                              line(3, "Discount", -1_000), taxLine(taxable: 11_000, amount: 908)])
        let display = try XCTUnwrap(customerEstimateDisplay(read, currency: "USD"))
        XCTAssertEqual(display.lines.map(\.description), ["Repair", "Discount", "Materials", "Sales tax (8.25%)"], "The server's order: tax stays last")
        XCTAssertEqual(display.amounts.subtotal, 12_000)
        XCTAssertEqual(display.amounts.taxes, [.init(label: "Sales tax (8.25%)", amount: 908)])
        XCTAssertEqual(display.amounts.total, 11_908)
        XCTAssertEqual(customerAmountRows(display.amounts, currency: "USD", invoice: false).map(\.label),
                       ["Subtotal", "Discounts and credits", "Sales tax (8.25%)", "Total"])
    }

    func testATaxChangeIsNotALineChange() throws {
        let before = try lines([line(1, "Repair", 10_000), taxLine(taxable: 10_000, amount: 825)])
        let after = try lines([line(1, "Repair", 10_000), line(2, "Valve", 2_000), taxLine(97, taxable: 12_000, amount: 990)])
        XCTAssertEqual(EstimateRevisionChange.compare(before, with: after).map(\.kind), [.same, .added])
    }

    func testAMembersPriceIsTaxedAtTheLowerPrice() throws {
        let source = #""source":{"kind":"price_book","priceBookItemId":"11111111-1111-4111-8111-111111111111","priceBookRevision":1,"originalDescription":"Repair","originalUnitPrice":{"amount":10000,"currency":"USD"},"overriddenFields":[]}"#
        let listed = line(1, "Repair", 10_000).replacingOccurrences(of: #""source":{"kind":"manual"}"#, with: source)
        let pricing = MemberPricing(isMember: true, discountPercent: 10, membership: nil)
        XCTAssertEqual(pricing.memberTotal(of: try lines([listed, taxLine(taxable: 10_000, amount: 825)])), 9_743) // 9000 + 742.5
        XCTAssertEqual(pricing.memberTotal(of: try lines([listed])), 9_000)
    }
}
