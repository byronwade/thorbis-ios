import XCTest
@testable import Thorbis

final class EstimateBuilderTests: XCTestCase {
    private func item(_ id: Int, _ description: String, kind: String, cents: Int) -> PriceBookListItem {
        PriceBookListItem(id: String(format: "00000000-0000-4000-8000-%012d", id), description: description,
                          unit: "each", kind: kind, taxClassification: "taxable",
                          sellPrice: FieldMoney(amount: cents, currency: "USD"), revision: 3, archivedAt: nil)
    }

    func testPriceBookItemsLandInTheirGroupWithWorkFirst() {
        var lines: [EstimateRevisionLineDraft] = []
        lines.addPriceBookItem(item(1, "Capacitor", kind: "material", cents: 14_500))
        lines.addPriceBookItem(item(2, "Diagnostic visit", kind: "service", cents: 8_900))
        lines.addPriceBookItem(item(3, "Labor", kind: "labor", cents: 14_000))

        XCTAssertEqual(lines.map(\.description), ["Diagnostic visit", "Labor", "Capacitor"])
        XCTAssertEqual(lines.map(\.group), [.work, .work, .material])
        XCTAssertEqual(lines.subtotal(.work), 22_900)
        XCTAssertEqual(lines.subtotal(.material), 14_500)
        XCTAssertEqual(lines.subtotal(), 37_400)
    }

    func testSecondTapAddsOneMoreInsteadOfADuplicate() {
        var lines: [EstimateRevisionLineDraft] = []
        let capacitor = item(1, "Capacitor", kind: "material", cents: 14_500)
        let first = lines.addPriceBookItem(capacitor)
        let second = lines.addPriceBookItem(capacitor)

        XCTAssertEqual(first, second)
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines[0].quantity, "2")
        XCTAssertEqual(lines.quantity(ofPriceBookItem: capacitor.id), 2)
    }

    func testCatalogAddsStayInTheRequestedGroup() throws {
        var lines: [EstimateRevisionLineDraft] = []
        let capacitor = item(1, "Capacitor", kind: "material", cents: 14_500)
        let workID = try XCTUnwrap(lines.addPriceBookItem(capacitor, to: .work))
        let materialID = try XCTUnwrap(lines.addPriceBookItem(capacitor, to: .material))
        XCTAssertNotEqual(workID, materialID)
        XCTAssertEqual(lines.lines(in: .work).map(\.quantity), ["1"])
        XCTAssertEqual(lines.lines(in: .material).map(\.quantity), ["1"])
        XCTAssertEqual(lines.addPriceBookItem(capacitor, to: .material), materialID)
        XCTAssertEqual(lines.lines(in: .material).map(\.quantity), ["2"])
        XCTAssertEqual(lines.lines(in: .work).map(\.quantity), ["1"])
        XCTAssertEqual(lines.lines(in: .work).quantity(ofPriceBookItem: capacitor.id), 1)
        XCTAssertEqual(lines.lines(in: .material).quantity(ofPriceBookItem: capacitor.id), 2)
        XCTAssertEqual(lines.quantity(ofPriceBookItem: capacitor.id), 3)
    }

    func testAnEditedLineIsNotBumpedAndCanResetToThePriceBook() throws {
        var lines: [EstimateRevisionLineDraft] = []
        let capacitor = item(1, "Capacitor", kind: "material", cents: 14_500)
        lines.addPriceBookItem(capacitor)
        lines[0].unitPrice = "130.00"
        lines[0].description = "Capacitor, customer supplied mount"
        XCTAssertTrue(lines[0].isEditedPriceBookLine)

        lines.addPriceBookItem(capacitor)
        XCTAssertEqual(lines.count, 2, "an edited line keeps its own price")

        lines.resetToPriceBook(id: lines[0].id)
        XCTAssertEqual(lines[0].description, "Capacitor")
        XCTAssertEqual(lines[0].unitPrice, "145.00")
        XCTAssertFalse(lines[0].isEditedPriceBookLine)
    }

    func testCustomLineTakesTheTypedWordsAndAskedGroup() throws {
        var lines: [EstimateRevisionLineDraft] = []
        lines.addPriceBookItem(item(1, "Capacitor", kind: "material", cents: 14_500))
        let id = try XCTUnwrap(lines.addCustomLine("  Haul away old unit ", to: .work))

        XCTAssertEqual(lines.first?.id, id)
        XCTAssertEqual(lines.first?.description, "Haul away old unit")
        XCTAssertEqual(lines.first?.unitPrice, "")
        XCTAssertNil(lines.subtotal(), "a line without a price has no total yet")
    }

    func testCustomDescriptionIsNotSilentlyShortened() throws {
        var lines: [EstimateRevisionLineDraft] = []
        let fullDescription = String(repeating: "scope ", count: 40) + "last words"
        let id = try XCTUnwrap(lines.addCustomLine(fullDescription, to: .work))
        XCTAssertEqual(lines.first(where: { $0.id == id })?.description, fullDescription)
    }

    func testCatalogDescriptionAndOriginalStayIntactWhenUTF16LimitIsExceeded() throws {
        var lines: [EstimateRevisionLineDraft] = []
        let fullDescription = String(repeating: "🚰", count: 101)
        let id = try XCTUnwrap(lines.addPriceBookItem(item(1, fullDescription, kind: "material", cents: 1200)))
        let line = try XCTUnwrap(lines.first { $0.id == id })
        XCTAssertEqual(line.description, fullDescription)
        XCTAssertEqual(line.priceBookOriginal?.description, fullDescription)
        XCTAssertEqual(line.estimateDescriptionProblem, .priceBookOriginalTooLong)
        lines[0].description = "Shortened for the customer"
        XCTAssertEqual(lines[0].estimateDescriptionProblem, .priceBookOriginalTooLong,
                       "Editing the line cannot change the server-owned catalog revision")
    }

    func testManualDescriptionLimitCountsUTF16AndRetainsText() throws {
        var lines: [EstimateRevisionLineDraft] = []
        let fullDescription = String(repeating: "🚰", count: 101)
        _ = try XCTUnwrap(lines.addCustomLine(fullDescription, to: .work))
        XCTAssertEqual(lines[0].description, fullDescription)
        XCTAssertEqual(lines[0].estimateDescriptionProblem, .tooLong)
        lines[0].description = String(repeating: "🚰", count: 100)
        XCTAssertNil(lines[0].estimateDescriptionProblem)
    }

    func testCreditDescriptionIsNotSilentlyShortened() throws {
        var lines: [EstimateRevisionLineDraft] = []
        let fullDescription = "Discount · " + String(repeating: "0", count: 201) + "%"
        let id = try XCTUnwrap(lines.addCreditLine(fullDescription, cents: 100))
        XCTAssertEqual(lines.first(where: { $0.id == id })?.description, fullDescription)
    }

    func testDragMovesWithinAndAcrossGroups() {
        var lines: [EstimateRevisionLineDraft] = []
        let a = lines.addCustomLine("A", to: .work)!
        let b = lines.addCustomLine("B", to: .work)!
        let c = lines.addCustomLine("C", to: .material)!

        lines.moveLine(id: b, before: a, group: .work)
        XCTAssertEqual(lines.map(\.description), ["B", "A", "C"])

        lines.moveLine(id: a, before: c, group: .material)
        XCTAssertEqual(lines.map(\.description), ["B", "A", "C"])
        XCTAssertEqual(lines.map(\.group), [.work, .material, .material])

        lines.moveLine(id: c, before: nil, group: .work)
        XCTAssertEqual(lines.map(\.description), ["B", "C", "A"])
        XCTAssertEqual(lines.map(\.group), [.work, .work, .material])
    }

    func testMoveUpAndDownStayInsideTheGroup() {
        var lines: [EstimateRevisionLineDraft] = []
        let a = lines.addCustomLine("A", to: .work)!
        _ = lines.addCustomLine("B", to: .work)
        let m = lines.addCustomLine("M", to: .material)!

        lines.moveLine(id: a, by: 1)
        XCTAssertEqual(lines.map(\.description), ["B", "A", "M"])
        lines.moveLine(id: a, by: 1)
        XCTAssertEqual(lines.map(\.description), ["B", "A", "M"], "the last Work line doesn't fall into Materials")
        lines.moveLine(id: m, by: -1)
        XCTAssertEqual(lines.map(\.description), ["B", "A", "M"])
        lines.moveLine(id: a, by: -1)
        XCTAssertEqual(lines.map(\.description), ["A", "B", "M"])
    }

    func testRemoveAndUndoRestoresThePosition() throws {
        var lines: [EstimateRevisionLineDraft] = []
        _ = lines.addCustomLine("A", to: .work)
        let b = lines.addCustomLine("B", to: .work)!
        _ = lines.addCustomLine("C", to: .work)

        let removed = try XCTUnwrap(lines.removeLine(id: b))
        XCTAssertEqual(lines.map(\.description), ["A", "C"])
        lines.restoreLine(removed.line, at: removed.index)
        XCTAssertEqual(lines.map(\.description), ["A", "B", "C"])
        lines.restoreLine(removed.line, at: removed.index)
        XCTAssertEqual(lines.count, 3, "undo twice doesn't duplicate")
    }

    func testDuplicateMakesANewLineBelow() throws {
        var lines: [EstimateRevisionLineDraft] = []
        let a = lines.addCustomLine("A", to: .work)!
        let copy = try XCTUnwrap(lines.duplicateLine(id: a))
        XCTAssertNotEqual(copy, a)
        XCTAssertEqual(lines.map(\.description), ["A", "A"])
    }

    func testLoadedPriceBookMaterialsMoveToMaterialsByCatalogKind() throws {
        let estimateJSON = #"{"id":"00000000-0000-4000-8000-000000000008","organizationId":"00000000-0000-4000-8000-000000000002","customerId":"00000000-0000-4000-8000-000000000003","createdByUserId":"00000000-0000-4000-8000-000000000004","status":"sent","currentRevisionNumber":2,"title":"Repair","lines":[{"id":"00000000-0000-4000-8000-000000000011","description":"Capacitor","quantity":1,"unitPrice":{"amount":14500,"currency":"USD"},"source":{"kind":"price_book","priceBookItemId":"00000000-0000-4000-8000-000000000001","priceBookRevision":3,"originalDescription":"Capacitor","originalUnitPrice":{"amount":15000,"currency":"USD"},"addedByUserId":"00000000-0000-4000-8000-000000000004","capturedAt":"2026-10-26T12:00:00Z","overriddenFields":["unit_price"]}},{"id":"00000000-0000-4000-8000-000000000012","description":"Repair","quantity":1,"unitPrice":{"amount":9000,"currency":"USD"},"source":{"kind":"manual","addedByUserId":"00000000-0000-4000-8000-000000000004","capturedAt":"2026-10-26T12:00:00Z"}}],"createdAt":"2026-10-26T12:00:00Z","updatedAt":"2026-10-26T12:00:00Z"}"#
        let estimate = try JSONDecoder().decode(EstimateRecord.self, from: Data(estimateJSON.utf8))
        var state = EstimateRevisionEditorState(estimate: estimate)
        XCTAssertTrue(state.lines[0].isEditedPriceBookLine, "the stored original price shows the edit")

        state.classify(kinds: ["00000000-0000-4000-8000-000000000001": "material"])
        XCTAssertEqual(state.lines.map(\.description), ["Repair", "Capacitor"])
        XCTAssertEqual(state.lines.map(\.group), [.work, .material])

        let request = try state.makeRequest(optionsFeatureEnabled: true, canDiscount: true)
        XCTAssertEqual(request.lines.map(\.description), ["Repair", "Capacitor"], "saved order is the order on screen")
    }

    func testACatalogRefreshNeverUndoesAGroupThePersonChose() throws {
        let estimateJSON = #"{"id":"00000000-0000-4000-8000-000000000008","organizationId":"00000000-0000-4000-8000-000000000002","customerId":"00000000-0000-4000-8000-000000000003","createdByUserId":"00000000-0000-4000-8000-000000000004","status":"sent","currentRevisionNumber":2,"title":"Repair","lines":[{"id":"00000000-0000-4000-8000-000000000011","description":"Capacitor","quantity":1,"unitPrice":{"amount":14500,"currency":"USD"},"source":{"kind":"price_book","priceBookItemId":"00000000-0000-4000-8000-000000000001","priceBookRevision":3,"addedByUserId":"00000000-0000-4000-8000-000000000004","capturedAt":"2026-10-26T12:00:00Z"}},{"id":"00000000-0000-4000-8000-000000000012","description":"Repair","quantity":1,"unitPrice":{"amount":9000,"currency":"USD"},"source":{"kind":"manual","addedByUserId":"00000000-0000-4000-8000-000000000004","capturedAt":"2026-10-26T12:00:00Z"}}],"createdAt":"2026-10-26T12:00:00Z","updatedAt":"2026-10-26T12:00:00Z"}"#
        let estimate = try JSONDecoder().decode(EstimateRecord.self, from: Data(estimateJSON.utf8))
        var state = EstimateRevisionEditorState(estimate: estimate)
        let kinds = ["00000000-0000-4000-8000-000000000001": "material"]

        // The person drags the capacitor ahead of Repair in Work before the catalog arrives.
        let capacitor = state.lines[0].id, repair = state.lines[1].id
        state.lines.moveLine(id: capacitor, before: repair, group: .work)
        state.classify(kinds: kinds)
        XCTAssertEqual(state.lines.map(\.description), ["Capacitor", "Repair"])
        XCTAssertEqual(state.lines.map(\.group), [.work, .work])

        // A line the catalog already sorted keeps the person's later move too.
        var loaded = EstimateRevisionEditorState(estimate: estimate)
        loaded.classify(kinds: kinds)
        loaded.lines.setGroup(id: loaded.lines[1].id, .work)
        loaded.classify(kinds: kinds)
        XCTAssertEqual(loaded.lines.map(\.group), [.work, .work])
    }

    // MARK: Percent discounts

    /// One change to the lines, then what the builder does after it.
    private func change(_ lines: inout [EstimateRevisionLineDraft], _ edit: (inout [EstimateRevisionLineDraft]) -> Void) {
        let old = lines
        edit(&lines)
        lines.settlePercentDiscounts(after: old)
    }

    func testAPercentDiscountStaysThatPercentWhenTheWorkChanges() throws {
        var lines: [EstimateRevisionLineDraft] = []
        lines.addPriceBookItem(item(1, "Capacitor", kind: "material", cents: 10_000), to: .material)
        change(&lines) { _ = $0.addCreditLine(EstimateDiscount.words(percent: "10"), cents: 1_000) }
        XCTAssertEqual(lines.map(\.unitPrice), ["100.00", "-10.00"])

        change(&lines) { $0[0].quantity = "3" }
        XCTAssertEqual(lines[1].unitPrice, "-30.00")
        XCTAssertEqual(lines[1].description, "Discount \u{00B7} 10%")

        // Half typed, the work has no total yet: nothing moves until it does.
        change(&lines) { $0[0].unitPrice = "" }
        XCTAssertEqual(lines[1].unitPrice, "-30.00")
        change(&lines) { $0[0].unitPrice = "50" }
        XCTAssertEqual(lines[1].unitPrice, "-15.00")
    }

    func testAZeroCentPercentBlocksANewEstimateUntilTheChargeRecovers() throws {
        var lines: [EstimateRevisionLineDraft] = [.init(description: "Repair", quantity: "1", unitPrice: "100")]
        let label = EstimateDiscount.words(percent: "0.1") + " \u{2014} Loyalty"
        change(&lines) { _ = $0.addCreditLine(label, cents: 10) }
        change(&lines) { $0[0].unitPrice = "3" }
        XCTAssertNil(lines.subtotal(), "The new estimate must not show or save $2.90")
        XCTAssertNil(lines[1].lineTotal)
        XCTAssertNil(EstimateRevisionEditorState.parsePrice(lines[1].unitPrice))
        XCTAssertNil(lines.discountPreview("1", percent: false, storesGroups: false))
        let invalid = lines
        XCTAssertFalse(lines.settlePercentDiscounts(after: invalid))
        change(&lines) { $0[0].description = "Replace washer" }
        XCTAssertNil(lines.subtotal())
        XCTAssertEqual(lines[1].description, label)
        XCTAssertTrue(lines[1].needsDiscountCorrection)
        change(&lines) { $0[0].unitPrice = "5" }
        XCTAssertEqual(lines[1].unitPrice, "-0.01")
        XCTAssertEqual(lines.subtotal(), 499)
        XCTAssertFalse(lines[1].needsDiscountCorrection)

        lines = invalid
        change(&lines) { $0[1].unitPrice = "-0.25" }
        XCTAssertEqual(lines[1].description, "Discount \u{2014} Loyalty")
        XCTAssertEqual(lines.subtotal(), 275)
    }

    func testZeroCentPercentPreventsSavingARevisionOrAnOption() throws {
        let estimate = try JSONDecoder().decode(EstimateRecord.self, from: Data(groupedEstimateJSON.utf8))
        for inOption in [false, true] {
            var state = EstimateRevisionEditorState(estimate: estimate)
            state.lines = [.init(description: "Repair", quantity: "1", unitPrice: "100")]
            state.lines.addCreditLine(EstimateDiscount.words(percent: "0.1"), cents: 10)
            state.options = [.init(id: UUID().uuidString, title: "Repair", description: "", lines: state.lines.copiedForNewOption())]
            let saved = state
            if inOption { state.options[0].lines[0].unitPrice = "3" } else { state.lines[0].unitPrice = "3" }
            state.settlePercentDiscounts(after: saved)
            XCTAssertTrue(state.needsDiscountCorrection)
            XCTAssertThrowsError(try state.makeRequest(optionsFeatureEnabled: true, canDiscount: true))
            let invalid = state
            if inOption { state.options[0].lines[0].unitPrice = "20" } else { state.lines[0].unitPrice = "20" }
            state.settlePercentDiscounts(after: invalid)
            XCTAssertFalse(state.needsDiscountCorrection)
            let request = try state.makeRequest(optionsFeatureEnabled: true, canDiscount: true)
            XCTAssertEqual(request.lines[1].unitPrice.amount, inOption ? -10 : -2)
            XCTAssertEqual(request.options?[0].lines[1].unitPrice.amount, inOption ? -2 : -10)
        }
    }

    func testHalfCentRoundsUpInTheDiscountPreviewAndAfterAPriceEdit() throws {
        var lines: [EstimateRevisionLineDraft] = [.init(description: "Repair", quantity: "1", unitPrice: "15")]
        XCTAssertEqual(lines.discountPreview("2.3", percent: true, storesGroups: true)?.cents, 35)
        lines[0].unitPrice = "100"
        lines.addCreditLine(EstimateDiscount.words(percent: "2.3"), cents: 230)
        change(&lines) { $0[0].unitPrice = "15" }
        XCTAssertEqual(lines[1].unitPrice, "-0.35")
        XCTAssertEqual(lines.subtotal(), 1_465)
    }

    func testAnOverLimitPercentCannotLeaveTheLastValidAmountInPlace() {
        var lines: [EstimateRevisionLineDraft] = [.init(description: "Repair", quantity: "1", unitPrice: "1000000")]
        let label = EstimateDiscount.words(percent: "60")
        lines.addCreditLine(label, cents: 60_000_000)
        let valid = lines
        lines[0].quantity = "2"
        let edited = lines
        lines.settlePercentDiscounts(after: valid)
        lines.settlePercentDiscounts(after: edited)
        XCTAssertNil(lines.subtotal())
        XCTAssertEqual(lines[1].description, label)
        change(&lines) { $0[0].unitPrice = "100" }
        XCTAssertEqual(lines[1].unitPrice, "-120.00")
    }

    func testASecondDiscountIsTakenOffWhatTheFirstLeft() throws {
        var lines: [EstimateRevisionLineDraft] = []
        lines.addPriceBookItem(item(1, "Capacitor", kind: "material", cents: 10_000), to: .material)
        change(&lines) { _ = $0.addCreditLine("Discount", cents: 2_000) }
        change(&lines) { _ = $0.addCreditLine("Discount \u{00B7} 10% \u{2014} Loyalty", cents: 800) }
        change(&lines) { $0[0].unitPrice = "200" }
        XCTAssertEqual(lines.map(\.unitPrice), ["200", "-20.00", "-18.00"], "an amount stays that amount")
        XCTAssertEqual(lines[2].description, "Discount \u{00B7} 10% \u{2014} Loyalty")
    }

    func testAnAmountTypedOverAPercentIsKeptAndNoLongerCalledAPercent() throws {
        var lines: [EstimateRevisionLineDraft] = []
        lines.addPriceBookItem(item(1, "Capacitor", kind: "material", cents: 10_000), to: .material)
        change(&lines) { _ = $0.addCreditLine("Discount \u{00B7} 10% \u{2014} Loyalty", cents: 1_000) }
        change(&lines) { $0[1].unitPrice = "-25" }
        XCTAssertEqual(lines[1].description, "Discount \u{2014} Loyalty")
        change(&lines) { $0[0].quantity = "2" }
        XCTAssertEqual(lines[1].unitPrice, "-25")
        // Words that only look like one are left alone.
        XCTAssertNil(EstimateDiscount.parse("Discount \u{00B7} 10% off labor"))
        XCTAssertNil(EstimateDiscount.parse("Rebate 10%"))
    }

    func testPercentageDiscountNeverUsesOrResubmitsTheServersSalesTax() throws {
        let json = #"""
        {
          "id":"00000000-0000-4000-8000-000000000008","organizationId":"00000000-0000-4000-8000-000000000002",
          "customerId":"00000000-0000-4000-8000-000000000003","createdByUserId":"00000000-0000-4000-8000-000000000004",
          "status":"draft","currentRevisionNumber":2,"title":"Repair","lines":[
            {"id":"00000000-0000-4000-8000-000000000011","description":"Repair","quantity":1,
             "unitPrice":{"amount":10000,"currency":"USD"},"source":{"kind":"manual"}},
            {"id":"00000000-0000-4000-8000-000000000012","description":"Sales tax (10%)","quantity":1,
             "unitPrice":{"amount":1000,"currency":"USD"},"tax":{"ratePercent":10,"taxableAmount":10000}}
          ],"createdAt":"2026-12-20T12:00:00Z","updatedAt":"2026-12-20T12:00:00Z"
        }
        """#
        let saved = EstimateRevisionEditorState(estimate: try JSONDecoder().decode(EstimateRecord.self, from: Data(json.utf8)))
        var edited = saved
        let preview = try XCTUnwrap(edited.lines.discountPreview("10", percent: true, storesGroups: false))
        XCTAssertEqual(preview.previous, 10_000)
        XCTAssertEqual(preview.cents, 1_000)
        XCTAssertEqual(preview.total, 9_000)
        _ = edited.lines.addCreditLine(EstimateDiscount.words(percent: "10"), cents: preview.cents)
        edited.settlePercentDiscounts(after: saved)
        XCTAssertEqual(edited.salesTax().map(\.cents), [900])
        XCTAssertEqual(edited.total(), 9_900)
        let request = try edited.makeRequest(optionsFeatureEnabled: true, canDiscount: true)
        XCTAssertEqual(request.lines.map(\.unitPrice.amount), [10_000, -1_000])
    }

    func testOnlyAChangeToTheWorkBehindASavedPercentRepricesIt() throws {
        let estimate = try JSONDecoder().decode(EstimateRecord.self, from: Data(groupedEstimateJSON.utf8))
        let label = EstimateDiscount.words(percent: "10")
        var state = EstimateRevisionEditorState(estimate: estimate)
        state.lines = [.init(description: "Repair", quantity: "1", unitPrice: "1000.00"),
                       .init(description: label, quantity: "1", unitPrice: "-75.00")]
        state.options = [.init(id: UUID().uuidString, title: "Repair", description: "", lines: state.lines.copiedForNewOption()),
                         .init(id: UUID().uuidString, title: "Replace", description: "", lines: state.lines.copiedForNewOption())]
        let saved = state
        state.title = "New title"
        state.options[0].title = "New name"
        state.options[1].lines[0].description = "Replace heater"
        state.settlePercentDiscounts(after: saved)
        XCTAssertEqual(state.lines[1].unitPrice, "-75.00")
        XCTAssertEqual(state.options.map { $0.lines[1].unitPrice }, ["-75.00", "-75.00"])

        let renamed = state
        state.options[1].lines[0].quantity = "2"
        state.settlePercentDiscounts(after: renamed)
        XCTAssertEqual(state.lines[1].unitPrice, "-75.00")
        XCTAssertEqual(state.options.map { $0.lines[1].unitPrice }, ["-75.00", "-200.00"])
        let request = try state.makeRequest(optionsFeatureEnabled: true, canDiscount: true)
        XCTAssertEqual(request.expectedRevisionNumber, estimate.currentRevisionNumber)
        XCTAssertEqual(request.lines[1].unitPrice.amount, -7_500)
        XCTAssertEqual(request.options?.map { $0.lines[1].unitPrice.amount }, [-7_500, -20_000])
        XCTAssertThrowsError(try state.makeRequest(optionsFeatureEnabled: true, canDiscount: false)) { error in
            XCTAssertEqual(error as? EstimateRevisionEditorError, .discountCapabilityRequired)
        }
    }

    private func savedPercentRevision() -> EstimateRevisionEditorState {
        func saved(_ price: Int, credit: Int) -> [FieldLine] {
            let net = price - credit
            return [
                .init(id: UUID().uuidString, description: "Heater", quantity: 1,
                      unitPrice: .init(amount: price, currency: "USD"), source: nil),
                .init(id: UUID().uuidString, description: EstimateDiscount.words(percent: "10"), quantity: 1,
                      unitPrice: .init(amount: -credit, currency: "USD"), source: nil),
                .init(id: UUID().uuidString, description: "Sales tax (10%)", quantity: 1,
                      unitPrice: .init(amount: net / 10, currency: "USD"), source: nil,
                      tax: .init(ratePercent: 10, taxableAmount: net))
            ]
        }
        let option = FieldEstimateOption(id: UUID().uuidString, title: "Repair", description: "",
                                         lines: saved(50_000, credit: 2_000), totalAmount: 52_800, currency: "USD")
        let estimate = EstimateRecord(id: UUID().uuidString, organizationId: UUID().uuidString,
                                      customerId: UUID().uuidString, createdByUserId: UUID().uuidString, locationId: nil,
                                      status: "sent", currentRevisionNumber: 2, title: "Heater",
                                      lines: saved(100_000, credit: 7_500), options: [option],
                                      createdAt: "", updatedAt: "", sentAt: nil, approvedAt: nil, declinedAt: nil)
        return EstimateRevisionEditorState(estimate: estimate)
    }

    /// SwiftUI observes both the person's edit and the price adjustment it triggers.
    private func revise(_ state: inout EstimateRevisionEditorState, _ edit: (inout EstimateRevisionEditorState) -> Void) {
        let before = state
        edit(&state)
        let typed = state
        if state.hasChanges { state.settlePercentDiscounts(after: before) }
        if state.hasChanges && state != typed { state.settlePercentDiscounts(after: typed) }
    }

    func testUndoingAQuantityChangeRestoresTheSavedCreditAndTaxEvenAfterARename() throws {
        var state = savedPercentRevision()
        XCTAssertEqual(state.total(), 101_750)
        revise(&state) { $0.lines[0].quantity = "2" }
        XCTAssertEqual(state.lines[1].unitPrice, "-200.00")
        revise(&state) { $0.title = "Heater replacement" }
        revise(&state) { $0.lines[0].quantity = "1" }
        XCTAssertEqual(state.lines[1].unitPrice, "-75.00")
        XCTAssertEqual(state.lines[1].description, EstimateDiscount.words(percent: "10"))
        XCTAssertEqual(state.total(), 101_750)
        let body = try state.makeRequest(optionsFeatureEnabled: true, canDiscount: true)
        XCTAssertEqual(body.lines.map(\.unitPrice.amount), [100_000, -7_500])
        XCTAssertEqual(body.options?[0].lines[1].unitPrice.amount, -2_000)
        revise(&state) { $0.title = "Heater" }
        XCTAssertFalse(state.hasChanges)
    }

    func testUndoingAnOptionPriceEditRestoresOnlyThatOptionsSavedDiscount() throws {
        var state = savedPercentRevision()
        let option = state.options[0].id
        revise(&state) { $0.lines[0].quantity = "2" }
        revise(&state) { $0.options[0].lines[0].unitPrice = "800" }
        XCTAssertEqual(state.options[0].lines[1].unitPrice, "-80.00")
        revise(&state) { $0.options[0].title = "Repair heater" }
        revise(&state) { $0.options[0].lines[0].unitPrice = "500" }
        XCTAssertEqual(state.total(optionID: option), 52_800)
        XCTAssertEqual(state.options[0].lines[1].description, EstimateDiscount.words(percent: "10"))
        let body = try state.makeRequest(optionsFeatureEnabled: true, canDiscount: true)
        XCTAssertEqual(body.lines.map(\.unitPrice.amount), [100_000, -20_000])
        XCTAssertEqual(body.options?[0].lines.map(\.unitPrice.amount), [50_000, -2_000])
    }

    func testUndoingWorkKeepsAnExplicitAmountOrMultipliedCreditFixed() throws {
        var state = savedPercentRevision()
        revise(&state) { $0.lines[0].quantity = "2"; $0.options[0].lines[0].quantity = "2" }
        revise(&state) { $0.lines[1].unitPrice = "-125"; $0.options[0].lines[1].quantity = "2" }
        revise(&state) { $0.lines[0].quantity = "1"; $0.options[0].lines[0].quantity = "1" }
        XCTAssertEqual(state.lines[1].description, "Discount")
        XCTAssertEqual(state.options[0].lines[1].description, "Discount")
        let body = try state.makeRequest(optionsFeatureEnabled: true, canDiscount: true)
        XCTAssertEqual(body.lines[1].unitPrice.amount, -12_500)
        XCTAssertEqual(body.options?[0].lines[1].quantity, 2)
        XCTAssertEqual(body.options?[0].lines[1].unitPrice.amount, -10_000)
    }

    func testRetypingAPriceKeepsTheOriginalCreditAndAManualAmountMatchingTheRateStaysFixed() throws {
        var state = savedPercentRevision()
        revise(&state) { $0.lines[0].unitPrice = "" }
        revise(&state) { $0.lines[0].unitPrice = "1000" }
        XCTAssertEqual(state.lines[1].unitPrice, "-75.00")
        revise(&state) { $0.lines[1].unitPrice = "-100.00" }
        revise(&state) { $0.lines[0].quantity = "2" }
        XCTAssertEqual(state.lines[1].description, "Discount")
        XCTAssertEqual(state.lines[1].unitPrice, "-100.00")
    }

    func testCopiedOptionAndLaterCreditRecoverTheirOwnSavedAmounts() throws {
        var state = savedPercentRevision()
        state.options[0].lines.addCreditLine(EstimateDiscount.words(percent: "5"), cents: 100)
        revise(&state) { $0.options[0].lines[0].quantity = "2" }
        XCTAssertEqual(state.options[0].lines.map(\.unitPrice), ["500.00", "-100.00", "-45.00"])
        let copy = try XCTUnwrap(state.copyOption(id: state.options[0].id))
        revise(&state) { $0.options[1].lines[0].quantity = "1" }
        XCTAssertEqual(state.options[1].id, copy)
        XCTAssertEqual(state.options[1].lines.map(\.unitPrice), ["500.00", "-20.00", "-1.00"])
        XCTAssertEqual(state.options[0].lines.map(\.unitPrice), ["500.00", "-100.00", "-45.00"])
    }

    func testReplacingASavedCreditQuantityKeepsItsAgreedUnitPriceThroughDeletion() {
        let label = EstimateDiscount.words(percent: "10") + " \u{2014} Loyalty"
        var lines: [EstimateRevisionLineDraft] = [.init(description: "Repair", quantity: "1", unitPrice: "1000")]
        _ = lines.addCreditLine(label, cents: 7_500)
        XCTAssertEqual(lines.subtotal(), 92_500)
        change(&lines) { $0[1].quantity = "" }
        XCTAssertNil(lines.subtotal())
        XCTAssertEqual(lines[1].description, label)
        change(&lines) { $0[1].quantity = "2" }
        XCTAssertEqual(lines[1].description, "Discount \u{2014} Loyalty")
        XCTAssertEqual(lines.subtotal(), 85_000)
        change(&lines) { $0[1].quantity = "22" }
        XCTAssertEqual(lines[1].unitPrice, "-75.00")
        XCTAssertEqual(lines[1].lineTotal, -165_000)
    }

    func testTypingACreditQuantityRemovesOnlyThePercentAndRetainsTheAmountAndReason() {
        let label = EstimateDiscount.words(percent: "10") + " \u{2014} Loyalty"
        var lines: [EstimateRevisionLineDraft] = [.init(description: "Repair", quantity: "1", unitPrice: "1000")]
        lines.addCreditLine(label, cents: 7_500)
        change(&lines) { $0[1].quantity = "" }
        XCTAssertEqual(lines[1].description, label)
        change(&lines) { $0[1].quantity = "1" }
        XCTAssertEqual(lines[1].description, label)
        XCTAssertEqual(lines[1].unitPrice, "-75.00", "Retyping the same quantity keeps the saved amount")
        change(&lines) { $0[1].quantity = "2" }
        XCTAssertEqual(lines[1].description, "Discount \u{2014} Loyalty")
        XCTAssertEqual(lines[1].lineTotal, -15_000)
        change(&lines) { $0[1].quantity = "1" }
        change(&lines) { $0[0].quantity = "3" }
        XCTAssertEqual(lines[1].unitPrice, "-75.00")
    }

    func testChangingALaterCreditDoesNotRepriceAnEarlierSavedCredit() {
        let label = EstimateDiscount.words(percent: "10")
        var lines: [EstimateRevisionLineDraft] = [.init(description: "Repair", quantity: "1", unitPrice: "1000")]
        lines.addCreditLine(label, cents: 7_500)
        lines.addCreditLine("Discount", cents: 1_000)
        lines.addCreditLine(label, cents: 9_150)
        change(&lines) { $0[2].unitPrice = "-25" }
        XCTAssertEqual(lines.map(\.unitPrice), ["1000", "-75.00", "-25", "-90.00"])
    }

    func testPercentageCreditsFollowCustomerOrderWithStoredGroupsAndRemainPercentages() {
        let label = EstimateDiscount.words(percent: "10")
        let lines: [EstimateRevisionLineDraft] = [
            .init(description: "Repair", quantity: "1", unitPrice: "500.00"),
            .init(description: "Discount", quantity: "1", unitPrice: "-200.00", group: .material),
            .init(description: label, quantity: "1", unitPrice: "-50.00", group: .work)
        ]
        for groups in [true, false] {
            var updated = lines
            updated[0].quantity = "2"
            let beforeAutomaticChange = updated
            updated.settlePercentDiscounts(after: lines, storesGroups: groups)
            updated.settlePercentDiscounts(after: beforeAutomaticChange, storesGroups: groups)
            XCTAssertEqual(updated[2].unitPrice, groups ? "-100.00" : "-80.00")
            XCTAssertEqual(updated[2].description, label)
        }
    }

    func testNewDiscountUsesWorkBeforeMaterialsWhenGroupsAreStored() throws {
        let lines: [EstimateRevisionLineDraft] = [
            .init(description: "Repair", quantity: "1", unitPrice: "1000.00"),
            .init(description: "Discount", quantity: "1", unitPrice: "-200.00", group: .material)
        ]
        var updated = lines
        let preview = try XCTUnwrap(lines.discountPreview("10", percent: true, storesGroups: true))
        XCTAssertEqual(preview, .init(previous: 80_000, cents: 10_000, total: 70_000))
        let id = try XCTUnwrap(updated.addCreditLine(EstimateDiscount.words(percent: "10"), cents: preview.cents, storesGroups: true))
        updated.settlePercentDiscounts(after: lines, storesGroups: true)
        let credit = try XCTUnwrap(updated.first { $0.id == id })
        XCTAssertEqual(credit.group, .work)
        XCTAssertEqual(credit.unitPrice, "-100.00")
        XCTAssertEqual(updated.subtotal(), 70_000)
        XCTAssertEqual(lines.discountPreview("10", percent: true, storesGroups: false),
                       .init(previous: 80_000, cents: 8_000, total: 72_000))
        XCTAssertEqual(lines.discountPreview("80", percent: true, storesGroups: true)?.total, 0)
        XCTAssertNil(lines.discountPreview("90", percent: true, storesGroups: true))
        XCTAssertNil(lines.discountPreview("801", percent: false, storesGroups: true))
    }

    func testPreviewRepricesALaterMaterialPercentAndRefusesToWipeItOut() throws {
        let lines: [EstimateRevisionLineDraft] = [
            .init(description: "Repair", quantity: "1", unitPrice: "1000.00"),
            .init(description: EstimateDiscount.words(percent: "20"), quantity: "1", unitPrice: "-200.00", group: .material)
        ]
        let preview = try XCTUnwrap(lines.discountPreview("10", percent: true, storesGroups: true))
        XCTAssertEqual(preview, .init(previous: 80_000, cents: 10_000, total: 72_000))
        var updated = lines
        updated.addCreditLine(EstimateDiscount.words(percent: "10"), cents: preview.cents, storesGroups: true)
        updated.settlePercentDiscounts(after: lines, storesGroups: true)
        XCTAssertEqual(updated.map(\.unitPrice), ["1000.00", "-100.00", "-180.00"])
        XCTAssertEqual(updated.subtotal(), preview.total)
        XCTAssertNil(lines.discountPreview("1000", percent: false, storesGroups: true))
        XCTAssertEqual(lines.discountPreview("900", percent: false, storesGroups: true),
                       .init(previous: 80_000, cents: 90_000, total: 8_000))
    }

    func testPreviewAndChangedQuantityUseMemberPriceAndKeepTheCatalogSource() throws {
        var lines: [EstimateRevisionLineDraft] = []
        lines.addPriceBookItem(item(3, "Heater", kind: "material", cents: 100_000))
        let member = MemberPricing(isMember: true, discountPercent: 20, membership: nil)
        let preview = try XCTUnwrap(lines.discountPreview("10", percent: true, storesGroups: false, memberPricing: member))
        XCTAssertEqual(preview, .init(previous: 80_000, cents: 8_000, total: 72_000))
        var updated = lines
        updated.addCreditLine(EstimateDiscount.words(percent: "10"), cents: preview.cents)
        updated.settlePercentDiscounts(after: lines, memberPricing: member)
        XCTAssertEqual(updated.memberTotal(member), preview.total)
        let previous = updated
        updated[0].quantity = "2"
        updated.settlePercentDiscounts(after: previous, memberPricing: member)
        XCTAssertEqual(updated.map(\.unitPrice), ["1000.00", "-160.00"])
        XCTAssertEqual(updated.memberTotal(member), 144_000)
        XCTAssertEqual(updated[0].source, lines[0].source)
        XCTAssertNil(lines.discountPreview("10.125", percent: true, storesGroups: false))
    }

    func testItemDestinationsCannotCollideWithANumberedPackageName() {
        func destinations(_ names: [String]) -> [(title: String, subtitle: String?)] {
            names.enumerated().map { index, name in
                EstimateRevisionOptionDraft(id: String(index), title: name, description: "", lines: [])
            }.itemDestinations
        }
        let unique = destinations([" Good ", "Better", "Best"])
        XCTAssertEqual(unique.map { $0.title }, ["Good", "Better", "Best"])
        XCTAssertEqual(unique[0].subtitle, "Option 1")

        let collision = destinations(["Option 2 · Best", "Best", " best "])
        XCTAssertEqual(collision.map { $0.title }, ["Option 1 · Option 2 · Best", "Option 2 · Best", "Option 3 · best"])
        XCTAssertTrue(collision.allSatisfy { $0.subtitle == nil })
        XCTAssertEqual(destinations(["", "Option 1"]).map { $0.title }, ["Option 1", "Option 2 · Option 1"])
        XCTAssertEqual(destinations([" ", ""]).map { $0.title }, ["Option 1", "Option 2"])
    }

    func testOptionDiscountFollowsOnlyItsOwnMaterialsAndMemberPrice() {
        for grouped in [false, true] {
            var lines: [EstimateRevisionLineDraft] = []
            lines.addPriceBookItem(item(1, "Valve", kind: "material", cents: 10_000))
            lines.addCreditLine(EstimateDiscount.words(percent: "10"), cents: 1_000, storesGroups: grouped)
            let other = EstimateRevisionOptionDraft(id: "other", title: "Other", description: "",
                                                    lines: [.init(description: "Inspection", quantity: "1", unitPrice: "75.00")])
            let original = [EstimateRevisionOptionDraft(id: "repair", title: "Repair", description: "", lines: lines), other]
            var options = [other, original[0]]
            options[1].lines.addPriceBookItem(item(2, "Pipe", kind: "material", cents: 10_000))
            options.settlePercentDiscounts(after: original, storesGroups: grouped, memberPricing: nil)
            XCTAssertEqual(options[0], other)
            XCTAssertEqual(options[1].lines.subtotal(), 18_000)
            XCTAssertEqual(options[1].lines.creationLines(storesGroups: grouped).first { $0.unitPrice.amount < 0 }?.unitPrice.amount, -2_000)
            XCTAssertTrue(options.awaitingMemberPrice(for: "member", pricedCustomerID: "previous"))
            let member = MemberPricing(isMember: true, discountPercent: 20, membership: nil)
            options.repricePercentDiscounts(from: nil, to: member, storesGroups: grouped)
            XCTAssertFalse(options.awaitingMemberPrice(for: "member", pricedCustomerID: "member"))
            XCTAssertEqual(options[1].lines.memberTotal(member), 14_400)
            XCTAssertEqual(options[1].lines.first(where: \.isCredit)?.lineTotal, -1_600)
            XCTAssertEqual(options[0], other)
            options.repricePercentDiscounts(from: member, to: nil, storesGroups: grouped)
            XCTAssertEqual(options[1].lines.subtotal(), 18_000)
        }
    }

    func testOptionMembershipCheckDoesNotCombineUnrelatedPackages() {
        var catalog: [EstimateRevisionLineDraft] = []
        catalog.addPriceBookItem(item(1, "Valve", kind: "material", cents: 10_000))
        var manual = [EstimateRevisionLineDraft(description: "Visit", quantity: "1", unitPrice: "100.00")]
        manual.addCreditLine(EstimateDiscount.words(percent: "10"), cents: 1_000)
        let options = [EstimateRevisionOptionDraft(id: "valve", title: "Valve", description: "", lines: catalog),
                       EstimateRevisionOptionDraft(id: "visit", title: "Visit", description: "", lines: manual)]
        XCTAssertFalse(options.awaitingMemberPrice(for: "customer", pricedCustomerID: nil))
    }

    func testChangingCustomerRepricesOnlyCurrentPercentageCreditsBeforePresentation() throws {
        let member = MemberPricing(isMember: true, discountPercent: 20, membership: nil)
        for groups in [false, true] {
            var lines: [EstimateRevisionLineDraft] = []
            lines.addPriceBookItem(item(3, "Heater", kind: "material", cents: 10_000))
            let source = lines[0].source
            lines.addCreditLine(EstimateDiscount.words(percent: "10"), cents: 1_000, storesGroups: groups)
            let previous = lines
            XCTAssertTrue(lines.awaitingMemberPrice(for: "member", pricedCustomerID: "other"))
            lines.repricePercentDiscounts(from: nil, to: member, storesGroups: groups)
            XCTAssertFalse(lines.awaitingMemberPrice(for: "member", pricedCustomerID: "member"))
            lines.settlePercentDiscounts(after: previous, storesGroups: groups, memberPricing: member)
            XCTAssertEqual(lines.memberTotal(member), 7_200)
            let submitted = lines.creationLines(storesGroups: groups)
            XCTAssertEqual(submitted.first(where: { $0.source == source })?.unitPrice.amount, 10_000)
            XCTAssertEqual(submitted.first(where: { $0.unitPrice.amount < 0 })?.unitPrice.amount, -800)
            XCTAssertEqual(lines.first(where: \.isCredit)?.discountPercent, 10)

            XCTAssertTrue(lines.awaitingMemberPrice(for: "other", pricedCustomerID: "member"))
            lines.repricePercentDiscounts(from: member, to: nil, storesGroups: groups)
            XCTAssertFalse(lines.awaitingMemberPrice(for: "other", pricedCustomerID: "other"))
            XCTAssertEqual(lines.subtotal(), 9_000)
            XCTAssertEqual(lines.first(where: \.isCredit)?.lineTotal, -1_000)
        }
    }

    func testMemberPricingKeepsFixedCreditsAndRestoresTheAgreedAmountOnReturn() {
        let member = MemberPricing(isMember: true, discountPercent: 20, membership: nil)
        var lines: [EstimateRevisionLineDraft] = []
        lines.addPriceBookItem(item(3, "Heater", kind: "material", cents: 10_000))
        lines.addCreditLine(EstimateDiscount.words(percent: "10"), cents: 975)
        lines.addCreditLine("Agreed credit", cents: 325)
        lines.repricePercentDiscounts(from: nil, to: member, storesGroups: false)
        XCTAssertEqual(lines.map(\.unitPrice), ["100.00", "-8.00", "-3.25"])
        lines.repricePercentDiscounts(from: member, to: nil, storesGroups: false)
        XCTAssertEqual(lines.map(\.unitPrice), ["100.00", "-9.75", "-3.25"])
    }

    @MainActor
    func testUnconfirmedMemberPriceBlocksOnlyDependentCreditsUntilALiveRetry() async throws {
        let id = "00000000-0000-4000-8000-000000000021"
        let member = #"{"isMember":true,"discountPercent":20}"#
        let regular = #"{"isMember":false,"discountPercent":0}"#
        let api = APIClient(session: URLProtocolFixture.session([
            .init(503), .init(200, member), .init(200, regular),
        ]), baseURL: "https://app.thorbis.com")
        let scope = "estimate-member-" + UUID().uuidString
        api.savedCopyScope = scope
        let key = SavedCopies.key(origin: "https://app.thorbis.com", path: "/v1/customers/\(id)/member-pricing", query: [])
        SavedCopyStore.shared.write(Data(regular.utf8), scope: scope, key: key)
        SavedCopyStore.shared.waitForQueuedWrites()

        var lines: [EstimateRevisionLineDraft] = []
        lines.addPriceBookItem(item(3, "Heater", kind: "material", cents: 10_000))
        api.knownOffline = true
        let cached = await EstimateMemberPrice.load(id, api: api)
        XCTAssertEqual(cached.pricing?.isMember, false)
        XCTAssertNil(cached.verifiedCustomerID)
        XCTAssertFalse(lines.awaitingMemberPrice(for: id, pricedCustomerID: cached.verifiedCustomerID))
        lines.addCreditLine(EstimateDiscount.words(percent: "10"), cents: 1_000)
        XCTAssertTrue(lines.awaitingMemberPrice(for: id, pricedCustomerID: cached.verifiedCustomerID))

        let failed = await EstimateMemberPrice.load(id, api: api, retry: true)
        XCTAssertTrue(failed.needsRetry(for: id))
        XCTAssertTrue(lines.awaitingMemberPrice(for: id, pricedCustomerID: failed.verifiedCustomerID))
        let verified = await EstimateMemberPrice.load(id, api: api, retry: true)
        XCTAssertFalse(verified.needsRetry(for: id))
        XCTAssertEqual(verified.verifiedCustomerID, id)
        lines.repricePercentDiscounts(from: failed.pricing, to: verified.pricing, storesGroups: false)
        XCTAssertEqual(lines.memberTotal(verified.pricing), 7_200)
        XCTAssertFalse(lines.awaitingMemberPrice(for: id, pricedCustomerID: verified.verifiedCustomerID))
        XCTAssertTrue(lines.awaitingMemberPrice(for: "other", pricedCustomerID: verified.verifiedCustomerID))

        let nonmember = await EstimateMemberPrice.load(id, api: api, retry: true)
        XCTAssertEqual(nonmember.verifiedCustomerID, id)
        lines.repricePercentDiscounts(from: verified.pricing, to: nonmember.pricing, storesGroups: false)
        XCTAssertEqual(lines.subtotal(), 9_000)
        XCTAssertTrue(URLProtocolFixture.recorded.allSatisfy { $0.header("Cache-Control") == "no-cache" })
    }

    func testOnlyOfficePrecisionPercentagesAreRepriced() {
        for rate in ["10", ".5", "2.", "12.34", "100.00"] {
            XCTAssertNotNil(EstimateDiscount.rate(rate), rate)
            XCTAssertNotNil(EstimateDiscount.parse(EstimateDiscount.words(percent: rate)), rate)
        }
        for rate in ["12.345", ".123", "10junk", "1e2", "-2", "1.2.3"] {
            XCTAssertNil(EstimateDiscount.rate(rate), rate)
            XCTAssertNil(EstimateDiscount.parse(EstimateDiscount.words(percent: rate)), rate)
        }
        let historical = EstimateDiscount.words(percent: "12.345")
        var lines: [EstimateRevisionLineDraft] = [.init(description: "Repair", quantity: "1", unitPrice: "1000")]
        lines.addCreditLine(historical, cents: 12_345)
        change(&lines) { $0[0].quantity = "2" }
        XCTAssertEqual(lines[1].description, historical)
        XCTAssertEqual(lines[1].unitPrice, "-123.45")
    }

    // MARK: Materials switch (EB-13)

    private let groupedEstimateJSON = #"{"id":"00000000-0000-4000-8000-000000000008","organizationId":"00000000-0000-4000-8000-000000000002","customerId":"00000000-0000-4000-8000-000000000003","createdByUserId":"00000000-0000-4000-8000-000000000004","status":"sent","currentRevisionNumber":2,"title":"Repair","lines":[{"id":"00000000-0000-4000-8000-000000000012","description":"Repair","quantity":1,"unitPrice":{"amount":9000,"currency":"USD"},"group":"work"},{"id":"00000000-0000-4000-8000-000000000011","description":"Capacitor","quantity":1,"unitPrice":{"amount":14500,"currency":"USD"},"group":"material","showToCustomer":false}],"createdAt":"2026-10-26T12:00:00Z","updatedAt":"2026-10-26T12:00:00Z"}"#

    func testStoredGroupsAndTheSwitchLoadAsSaved() throws {
        let estimate = try JSONDecoder().decode(EstimateRecord.self, from: Data(groupedEstimateJSON.utf8))
        var state = EstimateRevisionEditorState(estimate: estimate)
        state.storesLineGroups = true
        XCTAssertEqual(state.lines.map(\.group), [.work, .material])
        XCTAssertFalse(state.lines.showsMaterials)
        XCTAssertFalse(state.hasChanges, "the saved group and switch are not an edit")

        // The catalog never re-sorts a group the server stored.
        state.classify(kinds: [:])
        XCTAssertEqual(state.lines.map(\.group), [.work, .material])

        state.lines.setShowsMaterials(true)
        XCTAssertTrue(state.hasChanges, "turning the switch on is a change to save")
        let request = try state.makeRequest(optionsFeatureEnabled: true, canDiscount: true)
        XCTAssertEqual(request.lines.map(\.group), ["work", "material"])
        XCTAssertEqual(request.lines.map(\.showToCustomer), [nil, nil], "shown is the default and is not sent")
    }

    func testTheSwitchHidesEveryMaterialIncludingOnesAddedLater() throws {
        var lines: [EstimateRevisionLineDraft] = []
        lines.addPriceBookItem(item(1, "Capacitor", kind: "material", cents: 14_500), to: .material)
        _ = lines.addCustomLine("Labor", to: .work)
        lines.setShowsMaterials(false)
        lines.addPriceBookItem(item(2, "Contactor", kind: "material", cents: 4_000), to: .material)
        XCTAssertFalse(lines.showsMaterials)
        let stored = lines.map { lines.storedPresentation(of: $0, storesGroups: true) }
        XCTAssertEqual(stored.map(\.group), ["work", "material", "material"])
        XCTAssertEqual(stored.map(\.showToCustomer), [nil, false, false])
    }

    func testAMaterialAddedWhileHiddenStaysHiddenAfterTheOthersGo() throws {
        var lines: [EstimateRevisionLineDraft] = []
        let first = lines.addPriceBookItem(item(1, "Capacitor", kind: "material", cents: 14_500), to: .material)
        lines.setShowsMaterials(false)
        let later = lines.addCustomLine("Fuse", to: .material)
        let copy = lines.duplicateLine(id: try XCTUnwrap(later))
        _ = lines.removeLine(id: try XCTUnwrap(first))
        XCTAssertNotNil(copy)
        XCTAssertFalse(lines.showsMaterials, "removing the first hidden material keeps the switch off")

        // Moving the only material keeps it hidden too.
        _ = lines.removeLine(id: try XCTUnwrap(copy))
        lines.setGroup(id: try XCTUnwrap(later), .material)
        XCTAssertFalse(lines.showsMaterials)
    }

    func testMovingALineSavedBeforeGroupsIsAChange() throws {
        let json = groupedEstimateJSON.replacingOccurrences(of: #","group":"work""#, with: "")
            .replacingOccurrences(of: #","group":"material","showToCustomer":false"#, with: "")
        let estimate = try JSONDecoder().decode(EstimateRecord.self, from: Data(json.utf8))
        var state = EstimateRevisionEditorState(estimate: estimate)
        state.storesLineGroups = true
        XCTAssertFalse(state.hasChanges)
        state.lines.setGroup(id: state.lines[1].id, .material)
        XCTAssertTrue(state.hasChanges, "dragging into Materials must be saved")
    }

    func testNothingNewIsSentUntilTheWorkspaceStoresGroups() throws {
        let estimate = try JSONDecoder().decode(EstimateRecord.self, from: Data(groupedEstimateJSON.utf8))
        var state = EstimateRevisionEditorState(estimate: estimate)
        state.lines.setShowsMaterials(true)
        XCTAssertFalse(state.hasChanges, "without the feature the switch is not shown or saved")
        state.title = "Repair visit"
        let request = try state.makeRequest(optionsFeatureEnabled: true, canDiscount: true)
        XCTAssertEqual(request.lines.map(\.group), [nil, nil])
        XCTAssertEqual(request.lines.map(\.showToCustomer), [nil, nil])
        let body = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
        XCTAssertFalse(body.contains("showToCustomer"))
        XCTAssertFalse(body.contains("\"group\""))
    }

    func testTheCustomerSeesHiddenMaterialsAsOneLineWithTheSameTotal() throws {
        let estimate = try JSONDecoder().decode(EstimateRecord.self, from: Data(groupedEstimateJSON.utf8))
        let shown = customerEstimateLines(estimate.lines)
        XCTAssertEqual(shown.map(\.description), ["Repair", "Materials"])
        XCTAssertEqual(shown.last?.unitPrice.amount, 14_500)
        XCTAssertEqual(paperLinesTotal(shown), paperLinesTotal(estimate.lines))
    }
}
