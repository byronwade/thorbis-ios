import XCTest

@MainActor
final class EstimateCreationRecoveryUITests: XCTestCase {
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
