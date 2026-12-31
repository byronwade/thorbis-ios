import XCTest

@MainActor
final class CustomerEstimateReviewUITests: XCTestCase {
    func testLargeTotalGetsFullWidthBeforeAndAfterSelection() {
        checkLargeTotal(textSize: "UICTContentSizeCategoryL")
    }

    func testLargeTotalRemainsIntactAtLargestText() {
        checkLargeTotal(textSize: "UICTContentSizeCategoryAccessibilityXXXL")
    }

    private func checkLargeTotal(textSize: String) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "present-estimate",
                               "--paper-preview-option-large-total", "-UIPreferredContentSizeCategoryName", textSize]
        app.launch()
        let price = "$1,199,999,880.00"
        let choice = app.buttons["Choose Repair"]
        XCTAssertTrue(choice.waitForExistence(timeout: 20))
        XCTAssertEqual(choice.value as? String, "Total \(price)")
        let expectedWidth = min(app.frame.width, 1000) - 32
        let initialWidth = choice.frame.width
        XCTAssertGreaterThanOrEqual(initialWidth, expectedWidth - 1)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == %@", "Choose Repair")).count, 1)
        choice.tap()
        let selected = app.buttons["Repair, selected"]
        XCTAssertTrue(selected.waitForExistence(timeout: 5))
        XCTAssertEqual(selected.value as? String, "Total \(price)")
        // PressStyle briefly scales the control. Check the settled width, including on iPad.
        XCTAssertTrue(selected.wait(for: \.frame.width, toEqual: initialWidth, timeout: 5))
        let review = app.buttons["customer-review-choice"]
        XCTAssertEqual(review.label, "Review Repair · \(price)")
        for _ in 0..<12 where !review.isHittable { app.swipeUp() }
        XCTAssertTrue(review.isHittable)
        review.tap()
        let approve = app.buttons["customer-estimate-approve"]
        XCTAssertTrue(approve.waitForExistence(timeout: 5))
        XCTAssertEqual(approve.label, "Approve Repair · \(price)")
        XCTAssertTrue(app.staticTexts[price].firstMatch.exists)
    }

    func testReviewGuidesWithoutChoosingAndKeepsTheSelectedPrice() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "present-estimate",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let review = app.buttons["customer-review-choice"]
        XCTAssertTrue(review.waitForExistence(timeout: 20))
        XCTAssertTrue(review.isEnabled)
        XCTAssertEqual(review.label, "Choose an option")
        review.tap()
        XCTAssertTrue(app.staticTexts["Choose one option to review its details."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["customer-estimate-approve"].exists)
        XCTAssertFalse(app.buttons["Choose this option"].exists)
        XCTAssertFalse(app.buttons["Repair, $480.00"].exists)
        let repair = app.buttons["Choose Repair"]
        XCTAssertTrue(repair.isHittable)
        XCTAssertFalse(repair.isSelected)
        XCTAssertEqual(repair.value as? String, "Total $480.00")
        if app.usesTabletLayout && app.frame.width >= 744 {
            let protect = app.buttons["Choose Repair and protect"]
            XCTAssertTrue(protect.waitForExistence(timeout: 5))
            XCTAssertEqual(repair.frame.minY, protect.frame.minY, accuracy: 1)
            XCTAssertLessThan(repair.frame.maxX, protect.frame.minX)
        }
        let original = repair.frame
        repair.tap()
        let selected = app.buttons["Repair, selected"]
        XCTAssertTrue(selected.waitForExistence(timeout: 5))
        XCTAssertTrue(selected.isSelected)
        XCTAssertEqual(selected.value as? String, "Total $480.00")
        XCTAssertTrue(selected.wait(for: \.frame.width, toEqual: original.width, timeout: 5))
        // A narrow iPad column may put Selected under the price. The layout test
        // measures that fallback at the 744 pt iPad's actual content width.
        if !app.usesTabletLayout || original.width >= 256 {
            XCTAssertEqual(selected.frame.height, original.height, accuracy: 1,
                           "Selecting shouldn't move the next option when the status fits")
        } else {
            XCTAssertGreaterThanOrEqual(selected.frame.height, original.height - 1)
        }
        XCTAssertEqual(review.label, "Review Repair · $480.00")
        review.tap()
        let approve = app.buttons["customer-estimate-approve"]
        XCTAssertTrue(approve.waitForExistence(timeout: 5))
        XCTAssertEqual(approve.label, "Approve Repair · $480.00")
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == %@", "Back to options")).count, 1)
        app.buttons["Change option"].tap()
        XCTAssertTrue(app.buttons["Repair, selected"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Choose one option to review its details."].exists)
    }

    func testLongOptionDescriptionCanBeReadWithoutSelectingIt() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "present-estimate", "--paper-preview-option-long-description"]
        app.launch()
        let choice = app.buttons["Choose Repair"]
        XCTAssertTrue(choice.waitForExistence(timeout: 30))
        let more = app.buttons["Show more, Repair option"]
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        assertMinimumTarget(more.frame, points: 56)
        more.tap()
        XCTAssertTrue(app.navigationBars["Description"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Final detail: we will explain the results")).firstMatch.waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        XCTAssertTrue(choice.waitForExistence(timeout: 5))
        choice.tap()
        XCTAssertTrue(app.buttons["Repair, selected"].waitForExistence(timeout: 5))
    }

    func testLongOptionReaderAtLargestText() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "present-estimate", "--paper-preview-option-long-description", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let more = app.buttons["Show more, Repair option"]
        XCTAssertTrue(more.waitForExistence(timeout: 30))
        for _ in 0..<8 where !more.exists { app.swipeUp() }
        XCTAssertTrue(more.waitForExistence(timeout: 20))
        for _ in 0..<8 where !more.isHittable { app.swipeUp() }
        XCTAssertTrue(more.isHittable)
        assertMinimumTarget(more.frame, points: 56)
        more.tap()
        XCTAssertTrue(app.navigationBars["Description"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Final detail: we will explain the results")).firstMatch.waitForExistence(timeout: 5))
    }

    func testOptionDescriptionClosesWhenSessionIsReplaced() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "present-estimate", "--paper-preview-option-long-description", "--paper-preview-description-replace-session"]
        app.launch()
        let more = app.buttons["Show more, Repair option"]
        XCTAssertTrue(more.waitForExistence(timeout: 30))
        more.tap()
        let reader = app.navigationBars["Description"]
        XCTAssertTrue(reader.waitForExistence(timeout: 10))
        XCTAssertTrue(reader.waitForNonExistence(timeout: 30))
    }

    func testOptionDescriptionDisappearsWhenSessionExpires() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "present-estimate", "--paper-preview-option-long-description", "--paper-preview-description-expire-session"]
        app.launch()
        let more = app.buttons["Show more, Repair option"]
        XCTAssertTrue(more.waitForExistence(timeout: 30))
        more.tap()
        let reader = app.navigationBars["Description"]
        XCTAssertTrue(reader.waitForExistence(timeout: 10))
        XCTAssertTrue(reader.waitForNonExistence(timeout: 30))
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Final detail: we will explain the results")).firstMatch.exists)
    }

    func testOpeningCannotApproveCallerTermsBeforeServerReadCompletes() {
        let app = preview(extra: ["--paper-preview-review-pending"])
        XCTAssertTrue(app.descendants(matching: .any)["customer-estimate-opening"].waitForExistence(timeout: 30))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Approve")).firstMatch.exists)
        XCTAssertFalse(app.staticTexts["You're approving"].exists)
        XCTAssertTrue(app.buttons["Not today"].exists)
        capture(app, "Opening the canonical estimate")
    }

    func testReviewShowsCanonicalChoiceDescriptionAndPrice() {
        let app = preview(extra: ["--paper-preview-canonical-estimate"])
        XCTAssertTrue(app.staticTexts["Reviewed protection"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["Verified surge protection"].exists)
        XCTAssertTrue(approveButton(app, total: "$543.21").exists)
        XCTAssertFalse(app.staticTexts["Surge protector, installed"].exists)
        capture(app, "Canonical customer estimate review")
    }

    func testFailedOpeningCanRetryWithoutApprovingStaleTerms() {
        let app = preview(extra: ["--paper-preview-canonical-estimate", "--paper-preview-review-failure"])
        let retry = app.buttons["Try again"]
        XCTAssertTrue(retry.waitForExistence(timeout: 30))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Approve")).firstMatch.exists)
        XCTAssertTrue(app.buttons["Not today"].exists)
        capture(app, "Estimate opening recovery")
        app.buttons["Restore sample connection"].tap()
        retry.tap()
        XCTAssertTrue(app.staticTexts["Reviewed protection"].waitForExistence(timeout: 10))
        XCTAssertTrue(approveButton(app, total: "$543.21").exists)
    }

    /// #161: the commit names the chosen option ("Approve Reviewed protection · $543.21", or
    /// "Approve · $543.21" when that doesn't fit). The exact total stays required.
    private func approveButton(_ app: XCUIApplication, total: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label ENDSWITH %@", "Approve", "· " + total)).firstMatch
    }

    private func preview(extra: [String]) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "present-estimate-review"] + extra
        app.launch()
        return app
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let proof = XCTAttachment(screenshot: app.screenshot())
        proof.name = name
        proof.lifetime = .keepAlways
        add(proof)
    }
}
