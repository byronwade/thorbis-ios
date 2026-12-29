import XCTest

/// Adding price book items to an estimate. Since #183 the catalog is a cart sheet behind each
/// section's "Add item" (`estimate-add-item`, its value names the section): picks land in the section
/// it was opened from, nothing saves from the sheet, and "Done" returns to the builder for review.
@MainActor
final class EstimateCatalogReviewUITests: XCTestCase {
    func testSavedCreditKeepsItsPriceWhenSteppedUpAndBackDown() {
        checkSavedCreditQuantity(typed: false)
    }

    func testSavedCreditKeepsItsPriceWhenQuantityIsTyped() {
        checkSavedCreditQuantity(typed: true)
    }

    func testUndoingAWorkQuantityChangeRestoresTheSavedCreditAndLeavesNothingToSave() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "estimate-revision", "--paper-preview-saved-credit"]
        app.launch()
        let repair = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Repair,")).firstMatch
        XCTAssertTrue(repair.waitForExistence(timeout: 30))
        for _ in 0..<4 where !repair.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(repair.isHittable)
        repair.tap()
        let save = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Save revised draft")).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        let savedTitle = save.label
        XCTAssertTrue(savedTitle.contains("925.00"))
        XCTAssertFalse(save.isEnabled)
        let increase = app.buttons["One more"]
        XCTAssertTrue(increase.waitForExistence(timeout: 10))
        increase.tap()
        XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        XCTAssertTrue(save.label.replacingOccurrences(of: ",", with: "").contains("1800.00"))
        app.buttons["Decrease quantity"].tap()
        XCTAssertTrue(save.wait(for: \.label, toEqual: savedTitle, timeout: 10))
        XCTAssertFalse(save.isEnabled)
    }

    func testAZeroCentPercentExplainsWhySaveIsBlockedUntilTheChargeRecovers() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "estimate-revision", "--paper-preview-saved-credit"]
        app.launch()
        let repair = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Repair,")).firstMatch
        XCTAssertTrue(repair.waitForExistence(timeout: 30))
        for _ in 0..<4 where !repair.isHittable { app.swipeUp(velocity: .slow) }
        repair.tap()
        let price = app.textFields["Price each in dollars"]
        XCTAssertTrue(price.waitForExistence(timeout: 10))
        price.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        let current = (price.value as? String) ?? ""
        price.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count) + "0.03")
        let save = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Save revised draft")).firstMatch
        let explanation = app.descendants(matching: .any)["field-problem"]
        XCTAssertTrue(explanation.waitForExistence(timeout: 10))
        XCTAssertTrue(save.exists)
        XCTAssertFalse(save.isEnabled)
        XCTAssertEqual(save.label, "Save revised draft")
        price.typeText(XCUIKeyboardKey.delete.rawValue + "5")
        XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        XCTAssertFalse(explanation.exists)
        XCTAssertTrue(save.label.contains("0.04"))
    }

    private func enterTwo(in app: XCUIApplication) {
        // A hardware keyboard can leave the number pad below the window even with focus.
        // Choose a single input path before sending the digit. Never retry a quantity edit.
        let two = app.keyboards.keys["2"].firstMatch
        if app.thorbisWaitToReach(two, timeout: 5) {
            two.tap()
        } else {
            app.typeKey("2", modifierFlags: [])
        }
    }

    private func checkSavedCreditQuantity(typed: Bool) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "estimate-revision", "--paper-preview-saved-credit"]
        app.launch()
        let line = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Discount · 10% — Loyalty")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 30))
        for _ in 0..<4 where !line.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(line.isHittable)
        XCTAssertTrue(line.label.contains("75.00"))
        line.tap()
        let quantity = app.textFields["Quantity"]
        XCTAssertTrue(quantity.waitForExistence(timeout: 10))
        let save = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Save revised draft")).firstMatch
        if typed {
            XCTAssertEqual(quantity.value as? String, "1")
            XCTAssertTrue(save.waitForExistence(timeout: 10))
            XCTAssertTrue(save.label.contains("925.00"))
            // Focusing recentres the row. A double tap can place the caret before
            // the 1 without selecting it. Tap to its right and delete it once.
            XCTAssertTrue(app.thorbisWaitToReach(quantity, timeout: 10))
            quantity.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
            app.typeText(XCUIKeyboardKey.delete.rawValue)
            // An empty quantity also reads as "1" (its placeholder). The draft
            // loses its total only once the editor has accepted the deletion.
            XCTAssertTrue(save.wait(for: \.label, toEqual: "Save revised draft", timeout: 10))
            enterTwo(in: app)
        } else {
            app.buttons["One more"].tap()
        }
        let description = app.waitForLineDescription()
        XCTAssertEqual(description.value as? String, "Discount — Loyalty")
        XCTAssertEqual(quantity.value as? String, "2")
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        XCTAssertTrue(save.label.contains("850.00"), "Two credits at the saved $75 price")
        if typed {
            // A deliberate second press must still enter a repeated digit.
            enterTwo(in: app)
            XCTAssertEqual(quantity.value as? String, "22")
        } else {
            app.buttons["Decrease quantity"].tap()
            XCTAssertEqual(quantity.value as? String, "1")
            XCTAssertEqual(description.value as? String, "Discount — Loyalty")
            XCTAssertTrue(save.label.contains("925.00"), "Going back to one keeps the fixed price")
        }
    }

    func testLongEstimateOptionCanAddFromItsHeading() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "estimate-revision", "--paper-preview-long-catalog-sections"]
        app.launch()
        XCTAssertTrue(app.textFields["Option package title"].waitForExistence(timeout: 30))
        let add = app.buttons.matching(identifier: "estimate-add-item-heading")
            .matching(NSPredicate(format: "value CONTAINS %@", "Full system replacement")).firstMatch
        for _ in 0..<8 where !add.exists { app.swipeUp() }
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        // Clear of the pinned total and commit at the bottom, which cover the lower part of the page.
        for _ in 0..<10 where !add.isHittable || add.frame.maxY > app.frame.height * 0.7 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)))
        }
        XCTAssertTrue(add.isHittable)
        XCTAssertGreaterThanOrEqual(add.frame.height, 44)
        add.tap()
        let destination = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "To ", "Full system replacement")).firstMatch
        XCTAssertTrue(destination.waitForExistence(timeout: 10))
        let search = app.textFields["price-book-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        app.waitForPriceBookFocus()
        search.typeText("Replace capacitor")
        let item = app.buttons["price-book-item-00000000-0000-4000-8000-000000009201"]
        XCTAssertTrue(item.waitForExistence(timeout: 10)); item.tap()
        let doneWithItem = app.buttons.matching(identifier: "price-book-done")
            .matching(NSPredicate(format: "label == %@", "Done · 1 item")).firstMatch
        XCTAssertTrue(doneWithItem.waitForExistence(timeout: 10), "The picker must confirm the item was added before closing")
        app.buttons["price-book-done"].tap()
        XCTAssertTrue(search.waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.textFields["Option package title"].exists)
        openPicker(add, in: app)
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        app.waitForPriceBookFocus()
        search.typeText("Replace capacitor")
        let selected = app.buttons.matching(identifier: "price-book-item-00000000-0000-4000-8000-000000009201")
            .matching(NSPredicate(format: "value == %@", "1 in draft")).firstMatch
        XCTAssertTrue(selected.waitForExistence(timeout: 10), "The added item must remain in the chosen option")
        app.buttons["price-book-done"].tap()
        let other = app.buttons.matching(identifier: "estimate-add-item-heading")
            .matching(NSPredicate(format: "value CONTAINS %@", "Second system option")).firstMatch
        for _ in 0..<12 where !other.exists { app.swipeUp() }
        XCTAssertTrue(other.waitForExistence(timeout: 10))
        openPicker(other, in: app)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "To ", "Second system option")).firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        app.waitForPriceBookFocus()
        search.typeText("Replace capacitor")
        let otherItem = app.buttons["price-book-item-00000000-0000-4000-8000-000000009201"]
        XCTAssertTrue(otherItem.waitForExistence(timeout: 10))
        XCTAssertEqual(otherItem.value as? String, "Not added", "A different option must not inherit the first option's draft quantity")
    }

    func testEstimateHeadingActionRespectsEditPermission() {
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "estimate-revision", "--paper-preview-long-catalog-sections", "--paper-preview-deny-document-edit"]
        app.launch()
        XCTAssertTrue(app.textFields["Option package title"].waitForExistence(timeout: 30))
        let add = app.buttons.matching(identifier: "estimate-add-item-heading")
            .matching(NSPredicate(format: "value CONTAINS %@", "Full system replacement")).firstMatch
        for _ in 0..<8 where !add.exists { app.swipeUp() }
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        XCTAssertFalse(add.isEnabled)
    }

    func testEstimateHeadingActionRespectsLineLimit() {
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "estimate-revision", "--paper-preview-max-catalog-sections"]
        app.launch()
        XCTAssertTrue(app.textFields["Option package title"].waitForExistence(timeout: 30))
        let add = app.buttons.matching(identifier: "estimate-add-item-heading")
            .matching(NSPredicate(format: "value CONTAINS %@", "Full system replacement")).firstMatch
        // One look at a time. Each accessibility read of this 500-line screen takes 15 to 30 s on
        // CI, and `for … where !add.exists` read it on all eight passes after finding the button.
        var found = add.exists
        for _ in 0..<8 where !found {
            app.swipeUp()
            found = add.exists
        }
        XCTAssertTrue(found || add.waitForExistence(timeout: 20))
        XCTAssertFalse(add.isEnabled, "The option must respect its 500-line limit")
    }

    func testEstimateHeadingActionAtLargestText() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "estimate-revision", "--paper-preview-long-catalog-sections", "--paper-preview-large-option-range", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        XCTAssertTrue(app.textFields["Option package title"].waitForExistence(timeout: 30))
        let total = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "2 options", "The customer chooses one")).firstMatch
        XCTAssertTrue(total.waitForExistence(timeout: 10), "The full option summary must remain available")
        let low = app.staticTexts["estimate-total-value-0"]
        let high = app.staticTexts["estimate-total-value-1"]
        XCTAssertTrue(low.exists && high.exists, "Each end of the range needs its own visible line")
        XCTAssertEqual(low.label, "$120.00")
        XCTAssertEqual(high.label, "– $1,199,999.88")
        XCTAssertGreaterThanOrEqual(high.frame.minY, low.frame.maxY)
        XCTAssertLessThanOrEqual(high.frame.maxX, app.frame.maxX)
        for _ in 0..<20 where high.frame.maxY > app.frame.height * 0.68 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.48))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)))
        }
        XCTAssertLessThan(high.frame.maxY, app.frame.height * 0.75, "The full amount should be above the fixed save action")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Estimate total at largest text"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let add = app.buttons.matching(identifier: "estimate-add-item-heading")
            .matching(NSPredicate(format: "value CONTAINS %@", "Full system replacement")).firstMatch
        for _ in 0..<30 where !add.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.48))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)))
        }
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        XCTAssertTrue(add.isHittable, "Shortcut frame: \(add.frame); app hierarchy: \(app.debugDescription)")
        XCTAssertGreaterThanOrEqual(add.frame.height, 44)
        add.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "To ", "Full system replacement")).firstMatch.waitForExistence(timeout: 10))
    }

    func testShortEstimateOptionKeepsItsExistingAddAction() {
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "estimate-revision"]
        app.launch()
        XCTAssertTrue(app.textFields["Option package title"].waitForExistence(timeout: 30))
        let heading = app.buttons.matching(identifier: "estimate-add-item-heading")
            .matching(NSPredicate(format: "value CONTAINS %@", "Full system replacement")).firstMatch
        XCTAssertFalse(heading.exists)
        let existing = app.buttons.matching(identifier: "estimate-add-item")
            .matching(NSPredicate(format: "value CONTAINS %@", "Full system replacement")).firstMatch
        XCTAssertTrue(existing.exists)
    }

    func testCustomerMenuKeepsItsVisibleAccessibilityLabelWithoutOverride() {
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "new-estimate"]
        app.launch()
        let customer = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Danielle Marlowe")).firstMatch
        XCTAssertTrue(customer.waitForExistence(timeout: 30), "The customer menu must retain its visible label for accessibility")
    }

    func testNewEstimateCanReviewAddedItemsWithoutSavingFromSearch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "new-estimate", "--paper-preview-catalog-pages"]
        app.launch()
        app.openPriceBook(from: app.buttons.matching(identifier: "estimate-add-item").firstMatch)
        let search = app.waitForPriceBookSearch()
        XCTAssertTrue(search.exists)
        app.waitForPriceBookFocus()
        search.typeText("Replace capacitor")
        let item = app.buttons["price-book-item-00000000-0000-4000-8000-000000009201"]
        XCTAssertTrue(item.waitForExistence(timeout: 15))
        item.tap()
        let done = app.buttons["price-book-done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        XCTAssertEqual(done.label, "Done · 1 item")
        // Nothing saves from the price book: its only commit returns to the builder.
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Save estimate")).firstMatch.isHittable)
        done.tap()
        XCTAssertTrue(search.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.textFields["Estimate title"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Save estimate")).firstMatch.exists)
        // The added line sits collapsed in the builder; tapping it opens its fields for review.
        let added = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Replace capacitor")).firstMatch
        XCTAssertTrue(added.waitForExistence(timeout: 5))
        added.tap()
        XCTAssertTrue(app.waitForLineDescription(timeout: 5).exists)
    }

    func testLongCustomDescriptionRemainsEditableAndExplainsSaveLimit() {
        checkLongCustomDescriptionAtKeyboard(largeText: false)
    }

    func testLongCustomDescriptionAndSaveStayReachableAtLargestText() {
        checkLongCustomDescriptionAtKeyboard(largeText: true)
    }

    private func checkLongCustomDescriptionAtKeyboard(largeText: Bool) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "new-estimate"]
        if largeText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launch()
        app.openPriceBook(from: app.buttons.matching(identifier: "estimate-add-item").firstMatch)
        app.waitForPriceBookFocus()
        let search = app.waitForPriceBookSearch()
        XCTAssertTrue(search.exists)
        let fullDescription = String(repeating: "scope ", count: 40) + "last words"
        search.typeText(fullDescription)
        let add = app.buttons["price-book-add-custom"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        if largeText { XCTAssertLessThanOrEqual(add.frame.height, app.frame.height / 2, "A long query must not make the custom-item action taller than half the screen") }
        add.tap()
        let description = app.waitForLineDescription()
        XCTAssertTrue(description.exists)
        XCTAssertEqual(description.value as? String, fullDescription)
        let save = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Save estimate")).firstMatch
        let keyboardDone = app.keyboardDoneButton
        XCTAssertTrue(keyboardDone.waitForExistence(timeout: 5))
        // The price field takes focus a moment after the picker closes, so Done is there while the
        // keyboard is still coming up, and Save rides up with it. Compare the frames once both have
        // stopped moving; an overlap at rest still fails below.
        var previous: (CGRect, CGRect)?
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let frames = (save.frame, keyboardDone.frame)
            defer { previous = frames }
            guard let last = previous else { return false }
            return save.isHittable && last == frames
        }, object: save)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 10), .completed, "Save and the keyboard must come to rest")
        XCTAssertFalse(save.frame.intersects(keyboardDone.frame), "The keyboard Done control must not cover any part of Save")
        save.tap()
        let warning = app.waitForDescriptionLengthWarning()
        XCTAssertTrue(warning.exists)
        XCTAssertTrue(warning.isHittable, "The warning must remain visible while the keyboard is open")
        XCTAssertTrue(save.isHittable, "Save must remain reachable while the warning is displayed")
        XCTAssertEqual(description.value as? String, fullDescription)
    }

    func testRevisionShowsLengthWarningWhenSavingWithNumberKeyboardOpen() {
        continueAfterFailure = false
        let app = XCUIApplication()
        // This preview has a sent revision and valid manual/Price Book source identities.
        // The builder-line showcase intentionally includes incomplete Price Book provenance,
        // which correctly disables editing and is not a suitable editor fixture.
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "estimate-revision"]
        app.launch()
        let line = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Compressor diagnostic")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 30))
        line.tap()
        let description = app.waitForLineDescription(timeout: 30)
        XCTAssertTrue(description.exists)
        XCTAssertTrue(description.isEnabled, "The revision fixture must be editable with supported provenance")
        description.tap()
        description.typeText(String(repeating: "x", count: 201))
        let price = app.textFields["Price each in dollars"]
        XCTAssertTrue(price.waitForExistence(timeout: 5))
        price.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        let save = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Save revised draft")).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertTrue(save.isHittable)
        let keyboardDone = app.keyboardDoneButton
        XCTAssertTrue(keyboardDone.waitForExistence(timeout: 5))
        XCTAssertFalse(save.frame.intersects(keyboardDone.frame), "The keyboard Done control must not cover any part of Save")
        save.tap()
        XCTAssertTrue(app.waitForDescriptionLengthWarning().exists)
    }

    func testReviewKeepsCatalogItemInItsChosenOption() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "estimate-revision"]
        app.launch()
        let optionTitle = app.textFields["Option package title"]
        XCTAssertTrue(optionTitle.waitForExistence(timeout: 30))
        let optionAdd = app.buttons.matching(identifier: "estimate-add-item")
            .matching(NSPredicate(format: "value CONTAINS %@", "Full system replacement")).firstMatch
        XCTAssertTrue(optionAdd.waitForExistence(timeout: 10), "Each option has its own Add item")
        app.openPriceBook(from: optionAdd)
        let destination = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "To ", "Full system replacement")).firstMatch
        XCTAssertTrue(destination.exists, "The picker names the option it adds to")
        let search = app.waitForPriceBookSearch()
        XCTAssertTrue(search.exists)
        app.waitForPriceBookFocus()
        search.typeText("Replace capacitor")
        let item = app.buttons["price-book-item-00000000-0000-4000-8000-000000009201"]
        XCTAssertTrue(item.waitForExistence(timeout: 10))
        item.tap()
        app.buttons["price-book-done"].tap()
        XCTAssertTrue(search.waitForNonExistence(timeout: 5))
        XCTAssertTrue(optionTitle.waitForExistence(timeout: 5))
        app.openPriceBook(from: optionAdd)
        let searchAgain = app.waitForPriceBookSearch()
        XCTAssertTrue(searchAgain.exists)
        app.waitForPriceBookFocus()
        searchAgain.typeText("Replace capacitor")
        let added = app.buttons.matching(identifier: "price-book-item-00000000-0000-4000-8000-000000009201")
            .matching(NSPredicate(format: "value == %@", "1 in draft")).firstMatch
        XCTAssertTrue(added.waitForExistence(timeout: 10), "The added line must remain in the selected option")
    }

    /// A draft is edited like any estimate now: catalog review shows no "can't be saved" limit,
    /// and Save draft stays off only because nothing was changed.
    func testDraftEstimateShowsNoSaveLimitDuringCatalogReview() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "estimate-draft", "--paper-preview-catalog-pages"]
        app.launch()
        XCTAssertTrue(app.textFields["Estimate title"].waitForExistence(timeout: 30))
        XCTAssertFalse(app.staticTexts["Draft changes can't be saved yet."].exists)
        app.openPriceBook(from: app.buttons.matching(identifier: "estimate-add-item").firstMatch)
        let search = app.waitForPriceBookSearch()
        XCTAssertTrue(search.exists)
        app.waitForPriceBookFocus()
        XCTAssertFalse(app.staticTexts["Draft changes can't be saved yet."].exists)
        app.buttons["price-book-done"].tap()
        XCTAssertTrue(search.waitForNonExistence(timeout: 5))
        let save = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Save draft")).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled, "Nothing was changed")
    }

    private func openPicker(_ add: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(add.waitForExistence(timeout: 30))
        // Clear of the pinned total and commit at the bottom, which cover the lower part of the page.
        let clear = app.frame.height * 0.7
        for _ in 0..<10 where !add.isHittable || add.frame.maxY > clear {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)))
        }
        XCTAssertTrue(add.isHittable)
        add.tap()
        XCTAssertTrue(app.buttons["price-book-done"].waitForExistence(timeout: 5), "Add item opens the price book")
    }
}
