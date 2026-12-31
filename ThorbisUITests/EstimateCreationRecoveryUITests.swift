import XCTest

@MainActor
final class EstimateCreationRecoveryUITests: XCTestCase {
    func testEditingOnlyTheNamePreventsSwipeAndAsksBeforeDiscard() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "new-estimate"]
        app.launch()
        let name = app.textFields["Estimate title"]
        XCTAssertTrue(name.waitForExistence(timeout: 20))
        let done = app.buttons["keyboard-done"]
        XCTAssertFalse(done.exists)
        name.tap()
        name.typeText(" repair")
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        XCTAssertTrue(app.thorbisWaitToReach(done, timeout: 5))
        assertMinimumTarget(done.frame)
        XCTAssertLessThanOrEqual(done.frame.maxY, keyboard.frame.minY + 1)
        done.tap()
        XCTAssertTrue(app.waitForKeyboardToHide())
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        let edited = name.value as? String
        XCTAssertTrue(edited?.contains("repair") == true)
        if !app.usesTabletLayout {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
                .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.84)))
            XCTAssertTrue(name.exists)
            XCTAssertEqual(name.value as? String, edited)
        }
        app.buttons["Cancel"].tap()
        let discard = app.buttons["Discard changes"]
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(discard.waitForNonExistence(timeout: 5))
        XCTAssertEqual(name.value as? String, edited)
    }

    func testChangingOnlyTheCustomerRequiresConfirmation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "new-estimate",
                               "--paper-preview-estimate-recovery-standalone"]
        app.launch()
        let customer = app.buttons["estimate-customer"]
        XCTAssertTrue(customer.waitForExistence(timeout: 20))
        customer.tap()
        let alex = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Alex Petrov")).firstMatch
        XCTAssertTrue(alex.waitForExistence(timeout: 5))
        alex.tap()
        XCTAssertTrue(customer.wait(for: \.label, toEqual: "Alex P.", timeout: 5))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.buttons["Discard changes"].waitForExistence(timeout: 5))
    }

    func testUndoAfterOfferingOptionsRestoresTheLineToTheFirstPackage() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "new-estimate",
                               "--paper-preview-catalog-pages",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let search = app.textFields["estimate-inline-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 20))
        search.tap()
        search.typeText("Replace capacitor")
        let match = app.buttons["price-book-item-00000000-0000-4000-8000-000000009201"]
        XCTAssertTrue(match.waitForExistence(timeout: 10))
        match.tap()
        app.buttons["estimate-inline-search-done"].tap()
        let remove = app.buttons["Remove line"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        remove.tap()
        app.buttons["estimate-offer-options"].tap()
        app.buttons["Undo"].tap()
        XCTAssertEqual(app.textFields["Option package title"].value as? String, "Good")
        XCTAssertTrue(app.staticTexts["1 option"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["estimate-save"].label, "Save estimate · $125.00")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Replace capacitor")).firstMatch.exists)
    }

    func testInlineSearchKeepsTheSelectedPackageVisibleWhileTyping() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "new-estimate",
                               "--paper-preview-catalog-pages",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let add = app.buttons["estimate-offer-options"]
        XCTAssertTrue(add.waitForExistence(timeout: 20))
        add.tap()
        XCTAssertTrue(app.textFields["Option package title"].waitForExistence(timeout: 5))
        add.tap()
        let target = app.buttons["estimate-option-target"]
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        let search = app.textFields["estimate-inline-search"]
        search.tap()
        search.typeText("Replace capacitor")
        let match = app.buttons["price-book-item-00000000-0000-4000-8000-000000009201"]
        XCTAssertTrue(match.waitForExistence(timeout: 10))
        XCTAssertTrue(target.isHittable)
        XCTAssertEqual(target.label, "Add to Better")
        XCTAssertTrue(match.isHittable)
        match.tap()
        XCTAssertEqual(match.value as? String, "1 in draft")
        app.buttons["estimate-inline-search-done"].tap()
        XCTAssertEqual(target.label, "Add to Better")
        target.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Good")).firstMatch.tap()
        XCTAssertTrue(target.wait(for: \.label, toEqual: "Add to Good", timeout: 5))
        search.tap()
        search.typeText("Replace capacitor")
        XCTAssertTrue(match.waitForExistence(timeout: 10))
        XCTAssertEqual(match.value as? String, "Not added", "The first package must be untouched")
        match.tap()
        match.tap()
        XCTAssertEqual(match.value as? String, "2 in draft")
        app.buttons["estimate-inline-search-done"].tap()
        XCTAssertEqual(app.buttons["estimate-save"].label, "Save estimate · $125.00–$250.00")
    }

    func testLargeTextSearchShowsBothPricesAndPreservesCustomItemText() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "new-estimate",
                               "--paper-preview-catalog-pages", "--paper-preview-estimate-send",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        app.launch()
        let search = app.textFields["estimate-inline-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 20))
        XCTAssertTrue(search.wait(for: \.isHittable, toEqual: true, timeout: 5))
        search.tap()
        let query = "Replace capacitor"
        let focused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasKeyboardFocus == true"), object: search)
        XCTAssertEqual(XCTWaiter.wait(for: [focused], timeout: 5), .completed)
        search.typeText(query)
        let item = app.buttons["price-book-item-00000000-0000-4000-8000-000000009201"]
        XCTAssertTrue(item.waitForExistence(timeout: 10))
        XCTAssertTrue(item.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(item.label.contains("$125.00") && item.label.contains("$106.25"))
        if app.keyboardShowing && !app.usesTabletLayout && app.frame.height >= 844 {
            // At accessibility sizes the add button covers just the top of the result.
            // The following row proves that the price below that button also clears the keyboard.
            let followingRow = app.buttons["estimate-add-item"]
            XCTAssertTrue(followingRow.exists)
            XCTAssertLessThanOrEqual(followingRow.frame.minY, app.keyboards.firstMatch.frame.minY)
        }
        let custom = app.buttons["price-book-add-custom"]
        XCTAssertTrue(custom.isHittable)
        assertMinimumTarget(custom.frame)
        XCTAssertEqual(custom.label, "Add a custom item")
        XCTAssertEqual(custom.value as? String, query)
        custom.tap()
        let line = app.waitForLineDescription()
        XCTAssertTrue(line.exists)
        XCTAssertEqual(line.value as? String, query)
    }

    func testMovingFromSearchToTitleKeepsQueryWithOnlyOneDoneButton() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "new-estimate", "--paper-preview-catalog-pages"]
        app.launch()
        let search = app.textFields["estimate-inline-search"]
        let inlineDone = app.buttons["estimate-inline-search-done"]
        XCTAssertTrue(app.thorbisWaitToReach(search, timeout: 20))
        search.tap()
        search.typeText("Replace capacitor")
        XCTAssertTrue(inlineDone.waitForExistence(timeout: 5))
        let name = app.textFields["Estimate title"]
        // Price Book pins search near the top. Move the title clear of the sheet header.
        if !app.thorbisCanReach(name) {
            let start = search.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: -8, dy: 20))
            start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 160)),
                        withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        XCTAssertTrue(app.thorbisWaitToReach(name, timeout: 5))
        name.tap()
        XCTAssertTrue(app.thorbisWaitToReach(app.keyboardDoneButton, timeout: 5))
        XCTAssertFalse(inlineDone.exists)
        XCTAssertEqual(search.value as? String, "Replace capacitor")
        app.keyboardDoneButton.tap()
        XCTAssertTrue(app.waitForKeyboardToHide())
        XCTAssertTrue(app.thorbisWaitToReach(search, timeout: 5))
        search.tap()
        XCTAssertTrue(app.thorbisWaitToReach(inlineDone, timeout: 5))
        XCTAssertFalse(app.keyboardDoneButton.exists)
        inlineDone.tap()
        XCTAssertTrue(app.waitForKeyboardToHide())
    }

    func testInlineSearchCanAddAMatchWhileTypingAndReturnToBothSaveActions() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "new-estimate",
                               "--paper-preview-catalog-pages", "--paper-preview-estimate-send",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let search = app.textFields["estimate-inline-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 20))
        let filters = ["All", "Services", "Materials", "Labor", "Assemblies"].map { app.buttons[$0] }
        for filter in filters {
            XCTAssertTrue(filter.isHittable, filter.label)
            assertMinimumTarget(filter.frame)
            if search.frame.width >= 358 {
                XCTAssertEqual(filter.frame.midY, filters[0].frame.midY, accuracy: 1, filter.label)
            }
        }
        search.tap()
        search.typeText("Replace capacitor")
        let match = app.buttons["price-book-item-00000000-0000-4000-8000-000000009201"]
        XCTAssertTrue(match.waitForExistence(timeout: 10))
        XCTAssertTrue(match.wait(for: \.isHittable, toEqual: true, timeout: 5),
                      "The first match should be in reach without scrolling or dismissing the keyboard")
        XCTAssertFalse(app.buttons["keyboard-done"].exists, "Search already has its own Done button")
        match.tap()
        XCTAssertEqual(match.value as? String, "1 in draft")
        app.buttons["estimate-inline-search-done"].tap()
        let draft = app.buttons["estimate-save"]
        let present = app.buttons["estimate-present"]
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        XCTAssertTrue(present.waitForExistence(timeout: 5))
        XCTAssertEqual(draft.label, "Save draft")
        XCTAssertEqual(present.label, "Save & present · $125.00")
        XCTAssertTrue(draft.isHittable && present.isHittable)
    }

    func testEmptyOptionCanBeKeptAndFilledFromAPastEstimate() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "new-estimate",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let addOption = app.buttons["estimate-offer-options"]
        XCTAssertTrue(addOption.waitForExistence(timeout: 20))
        addOption.tap()
        app.buttons["Cancel"].tap()
        let discard = app.buttons["Discard changes"]
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(discard.waitForNonExistence(timeout: 5))
        let copy = app.buttons["estimate-copy-past"]
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        copy.tap()
        let first = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'estimate-copy-0'")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        first.tap()
        XCTAssertTrue(app.staticTexts["estimate-copied-note"].waitForExistence(timeout: 5))
        XCTAssertFalse(copy.exists)
        XCTAssertTrue(app.textFields["Option package title"].exists)
        XCTAssertTrue(app.buttons["estimate-save"].label.hasPrefix("Save estimate · $"))
    }

    func testMaterialsFromMoreGoToTheVisibleOption() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "new-estimate",
                               "--paper-preview-catalog-pages",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let option = app.buttons["estimate-offer-options"]
        XCTAssertTrue(option.waitForExistence(timeout: 20))
        option.tap()
        app.buttons["estimate-more"].tap()
        let paste = app.buttons["Paste a parts list"]
        XCTAssertTrue(paste.waitForExistence(timeout: 5))
        paste.tap()
        XCTAssertTrue(app.staticTexts["Adding to Good"].waitForExistence(timeout: 5))
        let book = app.buttons["Price book"].firstMatch
        XCTAssertTrue(book.waitForExistence(timeout: 5))
        book.tap()
        let search = app.textFields["Search price book"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("Replace capacitor")
        let item = app.buttons["price-book-item-00000000-0000-4000-8000-000000009201"]
        XCTAssertTrue(item.waitForExistence(timeout: 10))
        item.tap()
        let done = app.buttons["materials-price-book-done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        XCTAssertEqual(done.label, "Done · 1 item")
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.buttons["estimate-save"].label, "Save estimate · $125.00")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Replace capacitor")).firstMatch.exists)
        XCTAssertFalse(app.buttons["estimate-copy-past"].exists)
    }

    func testRepeatedOptionNamesRemainDistinctThroughSearchAndMaterials() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "new-estimate",
                               "--paper-preview-catalog-pages",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let add = app.buttons["estimate-offer-options"]
        XCTAssertTrue(add.waitForExistence(timeout: 20))
        add.tap()
        XCTAssertTrue(app.textFields["Option package title"].waitForExistence(timeout: 5))
        add.tap()
        let target = app.buttons["estimate-option-target"]
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        add.tap()
        XCTAssertTrue(target.wait(for: \.label, toEqual: "Add to Best", timeout: 5))
        app.buttons["Actions for Option 2 · Better"].tap()
        app.buttons["Remove option"].tap()
        XCTAssertTrue(app.buttons["Keep option"].waitForExistence(timeout: 5))
        app.buttons["Remove option"].tap()
        XCTAssertTrue(app.buttons["Actions for Option 2 · Best"].waitForExistence(timeout: 5))
        add.tap()
        XCTAssertTrue(target.wait(for: \.label, toEqual: "Add to Option 3 · Best", timeout: 5))
        target.tap()
        let second = app.buttons["Option 2 · Best"]
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        second.tap()
        XCTAssertTrue(target.wait(for: \.label, toEqual: "Add to Option 2 · Best", timeout: 5))
        app.buttons["estimate-more"].tap()
        let paste = app.buttons["Paste a parts list"]
        XCTAssertTrue(paste.waitForExistence(timeout: 5))
        paste.tap()
        XCTAssertTrue(app.staticTexts["Adding to Option 2 · Best"].waitForExistence(timeout: 5))
    }

    func testOptionDestinationCanChangeAndRemovingItRequiresConfirmation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "new-estimate",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let add = app.buttons["estimate-offer-options"]
        XCTAssertTrue(add.waitForExistence(timeout: 20))
        add.tap()
        XCTAssertTrue(app.textFields["Option package title"].waitForExistence(timeout: 5))
        add.tap()
        let target = app.buttons["estimate-option-target"]
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        XCTAssertEqual(target.label, "Add to Better")
        target.tap()
        let good = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Good")).firstMatch
        XCTAssertTrue(good.waitForExistence(timeout: 5))
        good.tap()
        XCTAssertTrue(target.wait(for: \.label, toEqual: "Add to Good", timeout: 5))
        let actions = app.buttons["Actions for Option 1 · Good"]
        XCTAssertTrue(actions.waitForExistence(timeout: 5))
        assertMinimumTarget(actions.frame)
        assertMinimumTarget(target.frame)
        actions.tap()
        app.buttons["Remove option"].tap()
        let keep = app.buttons["Keep option"]
        XCTAssertTrue(keep.waitForExistence(timeout: 5))
        keep.tap()
        XCTAssertTrue(keep.waitForNonExistence(timeout: 5))
        XCTAssertEqual(target.label, "Add to Good")
        actions.tap()
        app.buttons["Remove option"].tap()
        XCTAssertTrue(keep.waitForExistence(timeout: 5))
        app.buttons["Remove option"].tap()
        XCTAssertTrue(target.waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.textFields["Option package title"].value as? String, "Better")
    }

    func testEmptyEstimateShowsItemProblemWithoutSubmittingOrLosingShortcuts() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "new-estimate",
                               "--paper-preview-estimate-create-recovery",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        app.launch()
        let save = app.buttons["Save estimate"]
        XCTAssertTrue(save.waitForExistence(timeout: 20))
        XCTAssertTrue(save.isEnabled)
        save.tap()
        let error = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Add at least one item.")).firstMatch
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        XCTAssertTrue(error.isHittable)
        XCTAssertTrue(app.buttons["estimate-add-item"].isHittable)
        XCTAssertTrue(app.buttons["estimate-copy-past"].exists)
        let counts = app.staticTexts["estimate-recovery-request-counts"]
        waitForCounts(counts, "creates=0,links=0,estimateReads=0,jobReads=0")
    }

    func testAuthorityChangeDuringCreateDoesNotLinkBeforeFreshVerification() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "new-estimate",
                               "--paper-preview-estimate-create-recovery", "--paper-preview-estimate-create-hold",
                               "--paper-preview-estimate-recovery-normalized-dates", "--paper-preview-catalog-pages"]
        app.launch()
        addSampleItem(in: app)
        let save = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Save estimate")).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        save.tap()
        let counts = app.staticTexts["estimate-recovery-request-counts"]
        XCTAssertTrue(counts.waitForExistence(timeout: 10))
        waitForCounts(counts, "creates=1,links=0,estimateReads=0,jobReads=0")
        let revalidate = app.buttons["Revalidate sample"]
        XCTAssertTrue(revalidate.waitForExistence(timeout: 5))
        revalidate.tap()
        let retry = app.buttons["Retry adding to job"]
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        XCTAssertEqual(counts.value as? String, "creates=1,links=0,estimateReads=0,jobReads=0", "The old authority must not issue a link")
        XCTAssertFalse(app.textFields["Estimate title"].isEnabled, "The known saved estimate stays locked")
        retry.tap()
        waitForCounts(counts, "creates=1,links=1,estimateReads=1,jobReads=1")
        expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: retry)
        waitForExpectations(timeout: 10)
        retry.tap()
        assertOpenedSavedEstimate(in: app, counts: "creates=1,links=2,estimateReads=2,jobReads=2")
    }

    func testAuthorityRefreshRejectsChangedEstimateBeforeLink() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "new-estimate",
                               "--paper-preview-estimate-create-recovery", "--paper-preview-estimate-create-hold",
                               "--paper-preview-estimate-recovery-changed", "--paper-preview-catalog-pages"]
        app.launch()
        addSampleItem(in: app)
        let save = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Save estimate")).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        save.tap()
        let counts = app.staticTexts["estimate-recovery-request-counts"]
        XCTAssertTrue(counts.waitForExistence(timeout: 10))
        waitForCounts(counts, "creates=1,links=0,estimateReads=0,jobReads=0")
        app.buttons["Revalidate sample"].tap()
        let retry = app.buttons["Retry adding to job"]
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        retry.tap()
        // The refusal is shown only after the retry's fresh read and before any job read or link,
        // so once it is up the counts are final. Waiting for it first keeps a stalled simulator's
        // slow accessibility reads from running out the counts' own window; every check stays exact.
        let refused = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "saved estimate or your access changed")).firstMatch
        XCTAssertTrue(refused.waitForExistence(timeout: 30), "The retry must read the saved estimate fresh and refuse it")
        waitForCounts(counts, "creates=1,links=0,estimateReads=1,jobReads=0")
        XCTAssertFalse(app.textFields["Estimate title"].isEnabled)
    }

    func testDifferentCreatedLocationIsRetainedAndOnlyLinkedAfterFreshJobMatch() {
        checkDifferentCreatedLocation(jobMatches: true)
    }

    func testDifferentCreatedLocationIsNotLinkedToMismatchedJob() {
        checkDifferentCreatedLocation(jobMatches: false)
    }

    private func checkDifferentCreatedLocation(jobMatches: Bool) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "new-estimate",
                               "--paper-preview-estimate-create-recovery", "--paper-preview-estimate-recovery-other-location",
                               "--paper-preview-catalog-pages"]
        if jobMatches { app.launchArguments.append("--paper-preview-estimate-recovery-matching-location") }
        app.launch()
        addSampleItem(in: app)
        let save = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Save estimate")).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        save.tap()
        let retry = app.buttons["Retry adding to job"]
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        let counts = app.staticTexts["estimate-recovery-request-counts"]
        XCTAssertTrue(counts.waitForExistence(timeout: 5))
        waitForCounts(counts, "creates=1,links=0,estimateReads=0,jobReads=0")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "saved with a different location")).firstMatch.exists)
        retry.tap()
        let expected = jobMatches ? "creates=1,links=1,estimateReads=1,jobReads=1" : "creates=1,links=0,estimateReads=1,jobReads=1"
        waitForCounts(counts, expected)
        if jobMatches {
            expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: retry)
            waitForExpectations(timeout: 10)
            retry.tap()
            assertOpenedSavedEstimate(in: app, counts: "creates=1,links=2,estimateReads=2,jobReads=2")
        } else {
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "job or your access changed")).firstMatch.waitForExistence(timeout: 5))
            XCTAssertFalse(app.textFields["Estimate title"].isEnabled)
        }
    }

    func testSameAuthorityRetryRejectsAnEstimateChangedAfterLinkFailure() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "new-estimate",
                               "--paper-preview-estimate-create-recovery", "--paper-preview-catalog-pages",
                               "--paper-preview-estimate-recovery-changed-after-link"]
        app.launch()
        addSampleItem(in: app)
        let save = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Save estimate")).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        save.tap()
        let retry = app.buttons["Retry adding to job"]
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: retry)
        waitForExpectations(timeout: 10)
        retry.tap()
        let counts = app.staticTexts["estimate-recovery-request-counts"]
        waitForCounts(counts, "creates=1,links=1,estimateReads=1,jobReads=0")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "saved estimate or your access changed")).firstMatch.waitForExistence(timeout: 5))
    }

    func testCreatedEstimateWithChangedTermsRequiresReviewWithoutLinking() {
        checkUnexpectedCreatedResult(extra: "--paper-preview-estimate-recovery-changed-terms", standalone: false)
    }

    func testStandaloneEstimateWithUnexpectedLocationRequiresReview() {
        checkUnexpectedCreatedResult(extra: "--paper-preview-estimate-recovery-other-location", standalone: true)
    }

    private func checkUnexpectedCreatedResult(extra: String, standalone: Bool) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "new-estimate",
                               "--paper-preview-estimate-create-recovery", "--paper-preview-catalog-pages", extra]
        if standalone { app.launchArguments.append("--paper-preview-estimate-recovery-standalone") }
        app.launch()
        addSampleItem(in: app)
        let save = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Save estimate")).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        save.tap()
        let title = standalone ? "Open saved estimate" : "Retry adding to job"
        let action = app.buttons[title]
        XCTAssertTrue(action.waitForExistence(timeout: 10))
        XCTAssertFalse(action.isEnabled)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "details differ from your submission")).firstMatch.waitForExistence(timeout: 5))
        let counts = app.staticTexts["estimate-recovery-request-counts"]
        XCTAssertTrue(counts.waitForExistence(timeout: 5))
        waitForCounts(counts, "creates=1,links=0,estimateReads=0,jobReads=0")
    }

    func testLostGroupsRequireExplicitChoiceBeforeLinking() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "new-estimate",
                               "--paper-preview-estimate-create-recovery", "--paper-preview-catalog-pages",
                               "--paper-preview-estimate-group-feature", "--paper-preview-estimate-drop-groups"]
        app.launch()
        addSampleItem(in: app)
        let save = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Save estimate")).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        save.tap()
        let continueButton = app.buttons["Continue without groups"]
        XCTAssertTrue(continueButton.waitForExistence(timeout: 10))
        let counts = app.staticTexts["estimate-recovery-request-counts"]
        XCTAssertTrue(counts.waitForExistence(timeout: 5))
        waitForCounts(counts, "creates=1,links=0,estimateReads=0,jobReads=0")
        continueButton.tap()
        XCTAssertTrue(app.staticTexts["Continue without item groups?"].waitForExistence(timeout: 5))
        let confirmation = app.buttons.matching(identifier: "Continue without groups").allElementsBoundByIndex.first { $0.isHittable }
        XCTAssertNotNil(confirmation, "The confirmation action must be reachable")
        confirmation?.tap()
        let retry = app.buttons["Retry adding to job"]
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        retry.tap()
        assertOpenedSavedEstimate(in: app, counts: "creates=1,links=2,estimateReads=2,jobReads=2")
    }

    func testDroppedHiddenLineVisibilityBlocksLink() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "new-estimate",
                               "--paper-preview-estimate-create-recovery", "--paper-preview-catalog-pages",
                               "--paper-preview-estimate-group-feature", "--paper-preview-estimate-drop-visibility"]
        app.launch()
        addSampleItem(in: app)
        let visibility = app.switches["Show on estimate"]
        XCTAssertTrue(visibility.waitForExistence(timeout: 10))
        visibility.tap()
        let save = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Save estimate")).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        save.tap()
        let retry = app.buttons["Retry adding to job"]
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        XCTAssertFalse(retry.isEnabled)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "details differ from your submission")).firstMatch.waitForExistence(timeout: 5))
        let counts = app.staticTexts["estimate-recovery-request-counts"]
        waitForCounts(counts, "creates=1,links=0,estimateReads=0,jobReads=0")
    }

    private func addSampleItem(in app: XCUIApplication) {
        app.openPriceBook(from: app.buttons.matching(identifier: "estimate-add-item").firstMatch)
        // The moving field can pass over a row before the picker gives it keyboard focus.
        app.waitForPriceBookFocus()
        let search = app.waitForPriceBookSearch()
        XCTAssertTrue(search.exists)
        search.typeText("Replace capacitor")
        let item = app.buttons["price-book-item-00000000-0000-4000-8000-000000009201"]
        XCTAssertTrue(item.waitForExistence(timeout: 15))
        item.tap()
        let done = app.buttons["price-book-done"]
        done.tap()
        // Done must close the price book. If it does not, the next tap (Save, behind the sheet) lands
        // on the open picker instead and the failure shows up later as missing requests.
        XCTAssertTrue(done.waitForNonExistence(timeout: 10), "Done must close the price book and return to the estimate")
    }

    func testFailedLinkKeepsSavedEstimateLockedAndRetriesWithoutCreatingAgain() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "new-estimate",
                               "--paper-preview-estimate-create-recovery", "--paper-preview-catalog-pages"]
        app.launch()
        addSampleItem(in: app)
        let line = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Replace capacitor")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 10))
        line.tap()
        let description = app.waitForLineDescription()
        let quantity = app.textFields["Quantity"]
        let price = app.textFields.matching(NSPredicate(format: "label BEGINSWITH %@", "Price ")).firstMatch
        XCTAssertTrue(description.waitForExistence(timeout: 5))
        XCTAssertTrue(quantity.waitForExistence(timeout: 5))
        XCTAssertTrue(price.waitForExistence(timeout: 5))
        let originalDescription = description.value as? String
        let originalQuantity = quantity.value as? String
        let originalPrice = price.value as? String
        let save = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Save estimate")).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        save.tap()
        let retry = app.buttons["Retry adding to job"]
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        // Retry appears as soon as the create answers, before the link request goes out; the link's
        // failure arrives after it.
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "adding it to this job could not be confirmed")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["Estimate title"].isEnabled)
        XCTAssertFalse(app.buttons.matching(identifier: "estimate-add-item").firstMatch.isEnabled)
        XCTAssertTrue(description.exists)
        XCTAssertTrue(quantity.exists)
        XCTAssertTrue(price.exists)
        XCTAssertEqual(description.value as? String, originalDescription)
        XCTAssertEqual(quantity.value as? String, originalQuantity)
        XCTAssertEqual(price.value as? String, originalPrice)
        XCTAssertFalse(description.isEnabled)
        XCTAssertFalse(quantity.isEnabled)
        XCTAssertFalse(price.isEnabled)
        let counts = app.staticTexts["estimate-recovery-request-counts"]
        XCTAssertTrue(counts.waitForExistence(timeout: 5))
        waitForCounts(counts, "creates=1,links=1,estimateReads=0,jobReads=0")
        retry.tap()
        assertOpenedSavedEstimate(in: app, counts: "creates=1,links=2,estimateReads=1,jobReads=1")
    }

    /// Waits for the sample request counts. When they never arrive, the failure names the last
    /// value seen, so a run that went another way says which request it made.
    private func waitForCounts(_ counts: XCUIElement, _ expected: String, timeout: TimeInterval = 10,
                               file: StaticString = #filePath, line: UInt = #line) {
        let reached = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: counts)
        XCTAssertEqual(XCTWaiter.wait(for: [reached], timeout: timeout), .completed,
                       "Sample requests read \((counts.value as? String) ?? "nothing"), expected \(expected)", file: file, line: line)
    }

    private func assertOpenedSavedEstimate(in app: XCUIApplication, counts expected: String) {
        let detailCounts = app.staticTexts["estimate-recovery-detail-counts"]
        XCTAssertTrue(detailCounts.waitForExistence(timeout: 10), "The saved estimate detail must open")
        XCTAssertEqual(detailCounts.value as? String, expected)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "EST-008901")).firstMatch.waitForExistence(timeout: 10))
    }
}
