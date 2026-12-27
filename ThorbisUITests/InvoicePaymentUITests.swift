import XCTest

@MainActor
final class InvoicePaymentUITests: XCTestCase {
    func testValidInvoiceStillOffersSignatureAndCollection() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "invoice-detail", "--paper-preview-invoice-collection-authorized"]
        app.launch()
        XCTAssertTrue(app.staticTexts["invoice-detail-title"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["Collect payment"].waitForExistence(timeout: 10))
        // Paper 40C: asking for a signature lives in the invoice's menu.
        app.buttons["Customer view, edit or open the PDF"].tap()
        XCTAssertTrue(app.buttons["Get customer signature"].waitForExistence(timeout: 10))
    }
    func testValidInvoiceDetailOpensItsCollectionSheet() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "invoice-detail", "--paper-preview-invoice-collection-authorized"]
        app.launch()
        let collect = app.buttons["Collect payment"]
        XCTAssertTrue(collect.waitForExistence(timeout: 30))
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: collect)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 10), .completed, "Collect payment turns on once the payment history has loaded")
        collect.tap()
        XCTAssertTrue(app.buttons["received-payment-methods"].waitForExistence(timeout: 15))
    }
    func testValidDraftCanBeIssued() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "invoice-detail", "--paper-preview-invoice-detail-draft", "--paper-preview-invoice-collection-authorized"]
        app.launch()
        XCTAssertTrue(app.staticTexts["invoice-detail-title"].waitForExistence(timeout: 30))
        let issue = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Issue")).firstMatch
        XCTAssertTrue(issue.waitForExistence(timeout: 10))
        XCTAssertTrue(issue.isEnabled)
    }
    func testInvalidInvoiceAmountDoesNotOfferSignatureOrCollection() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "invoice-detail", "--paper-preview-invoice-overflow"]
        app.launch()
        XCTAssertTrue(app.staticTexts["invoice-invalid-total"].waitForExistence(timeout: 30), "An invalid amount needs an explicit unavailable state")
        // The amount can be drawn from the copy saved on this phone before the live invoice answers.
        // The page's menu exists only once it has, and collection is decided from that same live invoice.
        XCTAssertTrue(app.buttons["Customer view, edit or open the PDF"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Get customer signature"].exists)
        XCTAssertFalse(app.buttons["Collect payment"].exists)
    }

    func testInvalidDraftAmountCannotBeIssued() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "invoice-detail", "--paper-preview-invoice-detail-draft", "--paper-preview-invoice-overflow"]
        app.launch()
        XCTAssertTrue(app.staticTexts["invoice-invalid-total"].waitForExistence(timeout: 30))
        // The amount can be drawn from the copy saved on this phone before the live invoice answers.
        // The page's menu exists only once it has, and Issue is decided from that same live invoice.
        XCTAssertTrue(app.buttons["Customer view, edit or open the PDF"].waitForExistence(timeout: 10))
        let issue = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Issue")).firstMatch
        if issue.exists { XCTAssertFalse(issue.isEnabled, "An unverified amount must not be issued") }
    }

    func testValidDraftCanOpenDiscount() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "invoice-detail", "--paper-preview-invoice-detail-draft", "--paper-preview-invoice-discount-authorized"]
        app.launch()
        XCTAssertTrue(app.staticTexts["invoice-detail-title"].waitForExistence(timeout: 30))
        let menu = app.buttons["Customer view, edit or open the PDF"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10)); menu.tap()
        let discount = app.buttons["Add discount or credit"]
        XCTAssertTrue(discount.waitForExistence(timeout: 10)); discount.tap()
        XCTAssertTrue(app.buttons["invoice-discount-apply"].waitForExistence(timeout: 10))
    }

    func testInvalidDraftCannotOpenDiscount() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "invoice-detail", "--paper-preview-invoice-detail-draft", "--paper-preview-invoice-overflow", "--paper-preview-invoice-discount-authorized"]
        app.launch()
        XCTAssertTrue(app.staticTexts["invoice-invalid-total"].waitForExistence(timeout: 30))
        let menu = app.buttons["Customer view, edit or open the PDF"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10)); menu.tap()
        XCTAssertFalse(app.buttons["Add discount or credit"].exists)
    }
    func testReceivedPaymentMenuKeepsBankAndCardChoicesAndDirectCashCheck() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "invoice-payment"]
        app.launch()
        let menu = app.buttons["received-payment-methods"]
        XCTAssertTrue(menu.waitForExistence(timeout: 15))
        XCTAssertTrue(button("Check", in: app).exists)
        XCTAssertTrue(button("Cash", in: app).exists)
        menu.tap()
        let bank = app.buttons["Bank transfer (ACH) received"]
        let card = app.buttons["Card collected elsewhere"]
        XCTAssertTrue(bank.waitForExistence(timeout: 3))
        XCTAssertTrue(card.exists)
        bank.tap()
        let recordBank = button("Record $340.00 bank transfer received", in: app)
        XCTAssertTrue(recordBank.waitForExistence(timeout: 3))
        XCTAssertTrue(recordBank.isEnabled)
        capture(app, "Bank transfer received")
        recordBank.tap()
        XCTAssertTrue(app.staticTexts["Confirm bank transfer received"].waitForExistence(timeout: 3))
        // iOS 26 presents this as a popover; its outside-dismiss region replaces Cancel.
        if app.buttons["Cancel"].exists {
            app.buttons["Cancel"].tap()
        } else {
            app.otherElements["PopoverDismissRegion"].tap()
        }
        menu.tap()
        app.buttons["Card collected elsewhere"].tap()
        XCTAssertTrue(button("Record $340.00 card payment received", in: app).waitForExistence(timeout: 3))
        capture(app, "Card collected elsewhere")
    }

    func testLargestTextBankConfirmationKeepsActionsReachable() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "invoice-payment",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let menu = app.buttons["received-payment-methods"]
        XCTAssertTrue(menu.waitForExistence(timeout: 15))
        for _ in 0..<5 where !menu.isHittable { app.swipeUp() }
        XCTAssertTrue(menu.isHittable)
        menu.tap()
        let bank = app.buttons["Bank transfer (ACH) received"]
        XCTAssertTrue(bank.waitForExistence(timeout: 10))
        XCTAssertTrue(app.thorbisWaitToReach(bank, timeout: 10), "Bank transfer can be reached once the menu is up")
        bank.tap()
        let record = button("Record $340.00 bank transfer received", in: app)
        XCTAssertTrue(record.waitForExistence(timeout: 10))
        for _ in 0..<5 where !record.isHittable { app.swipeUp() }
        XCTAssertTrue(record.isHittable)
        record.tap()
        XCTAssertTrue(app.staticTexts["Confirm bank transfer received"].waitForExistence(timeout: 10))
        let cancel = app.buttons["Cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        XCTAssertTrue(cancel.isHittable)
        let confirm = button("Record $340.00 bank transfer received", in: app)
        XCTAssertTrue(confirm.exists)
        XCTAssertTrue(confirm.isHittable)
        capture(app, "Accessible bank transfer confirmation")
        cancel.tap()
    }

    func testReadyLinkShowsScannableCheckoutAndDoneReturnsToInvoice() {
        continueAfterFailure = false
        let app = linkPreview()
        // The page first, then its code: a failure says which of the two was late.
        XCTAssertTrue(app.buttons["check-invoice-payment-status"].waitForExistence(timeout: 30))
        let code = app.images["invoice-payment-qr"]
        XCTAssertTrue(code.waitForExistence(timeout: Self.firstCodeTimeout))
        XCTAssertTrue(app.buttons["share-invoice-payment-link"].exists)
        app.buttons["Copy link"].tap()
        XCTAssertTrue(app.buttons["Link copied"].waitForExistence(timeout: 3))
        // Paper 39C pins "Text the link instead" over the bottom edge. Check payment status is the
        // last thing on the page and starts under that pill, so bring it clear before tapping.
        let check = app.buttons["check-invoice-payment-status"]
        let share = app.buttons["share-invoice-payment-link"]
        let content = app.scrollViews.containing(.image, identifier: "invoice-payment-qr").firstMatch
        func clear() -> Bool { check.isHittable && check.frame.maxY <= share.frame.minY }
        for _ in 0..<5 where !clear() { content.swipeUp() }
        XCTAssertTrue(clear(), "Check payment status must scroll clear of the pinned link pill")
        check.tap()
        XCTAssertTrue(code.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Invoice paid"].exists)
        capture(app, "Invoice scan to pay")
        app.buttons["Done"].tap()
        XCTAssertTrue(code.waitForNonExistence(timeout: 5))
        XCTAssertTrue(button("Collect payment", in: app).waitForExistence(timeout: 5))
    }

    func testLargestTextAndDarkModeKeepSharingReachable() {
        continueAfterFailure = false
        let app = linkPreview(accessibleText: true)
        // The page first, then its code: a failure says which of the two was late.
        XCTAssertTrue(app.buttons["check-invoice-payment-status"].waitForExistence(timeout: 30))
        let code = app.images["invoice-payment-qr"]
        XCTAssertTrue(code.waitForExistence(timeout: Self.firstCodeTimeout))
        capture(app, "Scan to pay with accessible text")
        let share = app.buttons["share-invoice-payment-link"]
        let content = app.scrollViews.containing(.image, identifier: "invoice-payment-qr").firstMatch
        for _ in 0..<5 where !share.isHittable { content.swipeUp() }
        XCTAssertTrue(share.isHittable)
        XCTAssertTrue(app.buttons["Done"].isHittable)
        capture(app, "Accessible payment sharing")
    }

    func testExpiredLinkOffersRecoveryWithoutAnActiveQRCodeOrShare() {
        continueAfterFailure = false
        let app = linkPreview(expired: true)
        // The sheet opens first. Only after checking the invoice does it show the expired link.
        let check = app.buttons["check-invoice-payment-status"]
        XCTAssertTrue(check.waitForExistence(timeout: 30), "The payment link page opens")
        let checked = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: check)
        XCTAssertEqual(XCTWaiter.wait(for: [checked], timeout: 15), .completed, "The invoice check finishes")
        XCTAssertTrue(app.staticTexts["Payment link expired"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.images["invoice-payment-qr"].exists)
        XCTAssertFalse(app.buttons["share-invoice-payment-link"].exists)
        // The page re-checks the invoice after the link expires; Create waits for that check (CI 41ac2c7, shard 6).
        let create = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: app.buttons["Create new payment link"])
        XCTAssertEqual(XCTWaiter.wait(for: [create], timeout: 10), .completed, "An expired link offers a working Create new payment link")
        capture(app, "Expired payment link recovery")
    }

    /// The first code in a fresh process is slow to draw on a busy machine. On one CI machine the
    /// app's main thread did not answer for 18 seconds while it drew there, and the code appeared
    /// about 24 seconds into a 15 second wait (BYR-1839). The app now draws on a detached task,
    /// so the page answers meanwhile. How long the drawing takes there is not yet measured.
    private static let firstCodeTimeout: TimeInterval = 30

    private func linkPreview(expired: Bool = false, accessibleText: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "invoice-payment",
                               "--paper-preview-pay-link", expired ? "expired" : "ready"]
        if accessibleText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
                                    "-thorbis.appearance", "dark"]
        }
        app.launch()
        return app
    }

    private func button(_ title: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
