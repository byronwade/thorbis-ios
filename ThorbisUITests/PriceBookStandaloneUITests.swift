import XCTest

@MainActor
final class PriceBookStandaloneUITests: XCTestCase {
    func testLongItemAndHighPriceRemainVisibleInNarrowList() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "price-book", "--paper-preview-pricebook-long", "--paper-preview-pricebook-extreme", "-thorbis.appearance", "dark"]
        app.launch()
        let title = app.staticTexts["Commercial plumbing system inspection and complete replacement."]
        XCTAssertTrue(title.waitForExistence(timeout: 30))
        let price = app.staticTexts["$1,234,567.89"]
        XCTAssertTrue(price.exists)
        XCTAssertGreaterThan(title.frame.width, price.frame.width, "The amount must not crowd a long item name into an unreadably narrow column.")
        XCTAssertGreaterThan(price.frame.width, 0)
        capture("Price book narrow long title and high price")
    }

    func testLargestTextBoundsLongSummaryAndOpensFullDetails() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "price-book", "--paper-preview-pricebook-long", "--paper-preview-pricebook-extreme", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let title = app.staticTexts["Commercial plumbing system inspection and complete replacement."]
        XCTAssertTrue(title.waitForExistence(timeout: 30))
        let summary = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Assess the existing supply and drainage equipment")).firstMatch
        XCTAssertTrue(summary.exists)
        let price = app.staticTexts["$1,234,567.89"]
        XCTAssertTrue(price.exists)
        XCTAssertLessThan(summary.frame.height, price.frame.height * 3.2, "A long description should not dominate the catalog at large text sizes.")
        capture("Price book largest text bounded summary")
        title.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Final paragraph of the complete description.")).firstMatch.waitForExistence(timeout: 10))
        capture("Price book largest text full details")
    }

    func testStaleLongDescriptionRemainsReadableAtLargestText() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "price-book", "--paper-preview-pricebook-long", "--paper-preview-pricebook-extreme", "--paper-preview-pricebook-authority", "--paper-preview-pricebook-renew", "--paper-preview-pricebook-stable", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        XCTAssertTrue(app.buttons["Change sample access shortly"].waitForExistence(timeout: 30))
        app.buttons["Change sample access shortly"].tap()
        XCTAssertTrue(app.staticTexts["Showing previously loaded items. Refresh to update."].waitForExistence(timeout: 20))
        let description = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Final paragraph of the complete description.")).firstMatch
        XCTAssertTrue(description.exists)
        XCTAssertGreaterThan(description.frame.height, 200)
        capture("Stale description before scrolling")
        for index in 0..<30 {
            if app.staticTexts["$1,234,567.89"].isHittable { break }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.80))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.66))
            start.press(forDuration: 0.1, thenDragTo: end)
            capture("Stale description scroll \(index + 1)")
        }
        XCTAssertTrue(app.staticTexts["$1,234,567.89"].isHittable)
        capture("Price book stale long description and high price, largest text")
    }

    func testLargeTextKeepsItemAndPriceReadableAndOpensFullDescription() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "price-book", "--paper-preview-pricebook-long", "-thorbis.appearance", "dark", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let title = app.staticTexts["PEX copper crimp ring pack: 1-in."]
        XCTAssertTrue(title.waitForExistence(timeout: 30))
        for _ in 0..<8 where !title.isHittable { app.swipeUp() }
        XCTAssertTrue(title.isHittable)
        let price = app.staticTexts["$15.13"]
        XCTAssertTrue(price.exists)
        // The amount is one line of the same 15pt size (#212's compact ramp shrank both, so a fixed
        // 110pt floor no longer meant "wraps"): the name must take clearly more than one line.
        // On a phone the name needs more than one line. The iPad's readable column holds it whole on
        // one; either way it is never shorter than its price's line (truncated or squeezed).
        if app.usesTabletLayout {
            XCTAssertGreaterThanOrEqual(title.frame.height, price.frame.height, "The complete item name must show at the largest text size.")
        } else {
            XCTAssertGreaterThan(title.frame.height, price.frame.height * 1.5, "The complete item name must wrap at the largest text size.")
        }
        XCTAssertGreaterThanOrEqual(price.frame.minY, title.frame.maxY, "At the largest text size, the amount should have room below the item name.")
        capture("Price book largest text title")
        for _ in 0..<8 where !price.isHittable { app.swipeUp() }
        XCTAssertTrue(price.isHittable)
        capture("Price book largest text amount")
        for _ in 0..<8 where !title.isHittable { app.swipeDown() }
        XCTAssertTrue(title.isHittable)
        title.tap()
        let details = app.staticTexts["PEX copper crimp ring pack: 1-in. Ten rings for matching-size PEX; tool calibration remains required."]
        XCTAssertTrue(details.waitForExistence(timeout: 10))
    }

    private func launch(admin: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "price-book", "--paper-preview-pricebook-long"]
        if admin { app.launchArguments.append("--paper-preview-pricebook-admin") }
        app.launch()
        return app
    }

    /// Paper 34: the kinds are segments under the search field ("All · 6", "Material", …).
    private func chooseCategory(_ name: String, in app: XCUIApplication) {
        let choice = app.buttons[name]
        XCTAssertTrue(choice.waitForExistence(timeout: 5), app.debugDescription)
        choice.tap()
        XCTAssertTrue(choice.isSelected, "\(name) should be the chosen segment")
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testReadableListAndFullDetailsWithoutAdministrativeAccess() {
        continueAfterFailure = false
        let app = launch()
        let title = app.staticTexts["PEX copper crimp ring pack: 1-in."]
        XCTAssertTrue(title.waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["$15.13"].exists)
        XCTAssertTrue(app.staticTexts["Ten rings for matching-size PEX; tool calibration remains required."].exists)
        XCTAssertTrue(app.staticTexts["10-pack"].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "thorbis-plumbing-demo-v1")).firstMatch.exists)
        capture("Price book with compact item")
        title.tap()
        let details = app.staticTexts["PEX copper crimp ring pack: 1-in. Ten rings for matching-size PEX; tool calibration remains required."]
        XCTAssertTrue(details.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "thorbis-plumbing-demo-v1")).firstMatch.exists)
        capture("Price book full description")
    }

    func testAdministrativeDetailAndGroupDisclosure() {
        continueAfterFailure = false
        let app = launch(admin: true)
        let title = app.staticTexts["PEX copper crimp ring pack: 1-in."]
        XCTAssertTrue(title.waitForExistence(timeout: 30))
        let group = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Material, 1")).firstMatch
        XCTAssertTrue(group.exists)
        group.tap()
        XCTAssertFalse(title.exists)
        group.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Add price book item"].exists)
        capture("Price book admin grouped list")
        title.tap()
        let details = app.staticTexts["PEX copper crimp ring pack: 1-in. Ten rings for matching-size PEX; tool calibration remains required."]
        XCTAssertTrue(details.waitForExistence(timeout: 10))
        capture("Price book admin item detail")
        XCTAssertTrue(app.buttons["Edit"].exists)
        app.buttons["Edit"].tap()
        XCTAssertTrue(app.textFields.matching(NSPredicate(format: "value CONTAINS %@", "[thorbis-plumbing-demo-v1:material-049]")).firstMatch.waitForExistence(timeout: 10))
    }

    func testMixedCatalogInDarkModeShowsReadableGroupedRows() {
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "price-book", "--paper-preview-pricebook-long", "--paper-preview-pricebook-many", "--paper-preview-pricebook-admin", "-thorbis.appearance", "dark"]
        app.launch()
        XCTAssertTrue(app.staticTexts["PEX copper crimp ring pack: 1-in."].waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["Copper reducer: 1-1/4 × 1-in."].exists)
        XCTAssertTrue(app.buttons["Add price book item"].exists)
        capture("Price book grouped dark catalog")
    }

    func testIncompleteListClearlyIdentifiesLoadedScope() {
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "price-book", "--paper-preview-pricebook-long", "--paper-preview-pricebook-partial"]
        app.launch()
        XCTAssertTrue(app.staticTexts["1 item loaded"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Material, 1 loaded")).firstMatch.exists)
        // The kinds are segments; the subtitle and the group label say the count is partial.
        let all = app.buttons["All · 1"]
        XCTAssertTrue(all.waitForExistence(timeout: 5))
        all.tap()
        let search = app.textFields["price-book-list-search"]
        search.tap()
        search.typeText("not in loaded items")
        XCTAssertTrue(app.staticTexts["No loaded items match. Load more items to search the rest."].waitForExistence(timeout: 10))
    }

    func testSearchRevealsMatchingItemsAfterGroupIsCollapsed() {
        let app = launch()
        let title = app.staticTexts["PEX copper crimp ring pack: 1-in."]
        XCTAssertTrue(title.waitForExistence(timeout: 30))
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Material, 1")).firstMatch.tap()
        XCTAssertFalse(title.exists)
        let search = app.textFields["price-book-list-search"]
        search.tap()
        search.typeText("PEX")
        XCTAssertTrue(title.waitForExistence(timeout: 10))
    }

    func testChoosingCollapsedCategoryRevealsItsItems() {
        let app = launch()
        let title = app.staticTexts["PEX copper crimp ring pack: 1-in."]
        XCTAssertTrue(title.waitForExistence(timeout: 30))
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Material, 1")).firstMatch.tap()
        XCTAssertFalse(title.exists)
        chooseCategory("Material", in: app)
        XCTAssertTrue(title.waitForExistence(timeout: 5))
    }

    func testChoosingAllRevealsPreviouslyCollapsedGroups() {
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "price-book", "--paper-preview-pricebook-long", "--paper-preview-pricebook-many"]
        app.launch()
        let title = app.staticTexts["PEX copper crimp ring pack: 1-in."]
        XCTAssertTrue(title.waitForExistence(timeout: 30))
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Material, 4")).firstMatch.tap()
        XCTAssertFalse(title.exists)
        chooseCategory("Service", in: app)
        chooseCategory("All · 6", in: app)
        XCTAssertTrue(title.waitForExistence(timeout: 5))
    }

    func testCopyNameAction() {
        let app = launch()
        let title = app.staticTexts["PEX copper crimp ring pack: 1-in."]
        XCTAssertTrue(title.waitForExistence(timeout: 30))
        title.press(forDuration: 1.0)
        app.buttons["Copy name"].tap()
    }

    func testCopyFullDescriptionAction() {
        let app = launch()
        let title = app.staticTexts["PEX copper crimp ring pack: 1-in."]
        XCTAssertTrue(title.waitForExistence(timeout: 30))
        title.press(forDuration: 1.0)
        app.buttons["Copy full description"].tap()
    }

    func testCopyStoredTextAction() {
        let app = launch()
        let title = app.staticTexts["PEX copper crimp ring pack: 1-in."]
        XCTAssertTrue(title.waitForExistence(timeout: 30))
        title.press(forDuration: 1.0)
        app.buttons["Copy stored text"].tap()
    }

    func testPermissionRevocationRetiresOpenLocalDetail() {
        assertAuthorityChangeRetiresDetail(switchWorkspace: false)
    }

    func testAuthorityRenewalReloadsListWithoutReusingOldItems() {
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "price-book", "--paper-preview-pricebook-long", "--paper-preview-pricebook-authority", "--paper-preview-pricebook-renew", "--paper-preview-pricebook-cache-test"]
        app.launch()
        let old = app.staticTexts["PEX copper crimp ring pack: 1-in."]
        XCTAssertTrue(old.waitForExistence(timeout: 30))
        app.buttons["Change sample access shortly"].tap()
        XCTAssertTrue(app.staticTexts["Showing previously loaded items. Refresh to update."].waitForExistence(timeout: 20))
        app.buttons["Refresh"].tap()
        XCTAssertTrue(app.staticTexts["Updated PEX rings."].waitForExistence(timeout: 20), "A new authority revision must fetch a new authorized list")
        XCTAssertFalse(old.exists)
    }

    func testRenewedAuthorityAndFailedRefreshKeepsPreviouslyLoadedPages() {
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "price-book", "--paper-preview-pricebook-long", "--paper-preview-pricebook-authority", "--paper-preview-pricebook-renew", "--paper-preview-pricebook-stable", "--paper-preview-pricebook-pages", "--paper-preview-pricebook-refresh-failure"]
        app.launch()
        let first = app.staticTexts["PEX copper crimp ring pack: 1-in."]
        XCTAssertTrue(first.waitForExistence(timeout: 30))
        app.buttons["Material, 50 loaded"].tap()
        app.buttons["Load more items"].tap()
        XCTAssertTrue(app.staticTexts["51 items"].waitForExistence(timeout: 10))
        app.buttons["Change sample access shortly"].tap()
        XCTAssertTrue(app.staticTexts["Showing previously loaded items. Refresh to update."].waitForExistence(timeout: 20))
        app.buttons["Refresh"].tap()
        XCTAssertTrue(app.staticTexts["Thorbis couldn\u{2019}t answer just now. Try again in a minute."].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["51 items"].exists)
        app.buttons["Material, 51"].tap()
        XCTAssertTrue(app.staticTexts["PEX copper crimp ring pack: 1-in. Ten rings for matching-size PEX; tool calibration remains required."].exists)
    }

    func testLoadMoreAfterAuthorityRenewalPreservesLoadedPage() {
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "price-book", "--paper-preview-pricebook-long", "--paper-preview-pricebook-authority", "--paper-preview-pricebook-renew", "--paper-preview-pricebook-stable", "--paper-preview-pricebook-pages"]
        app.launch()
        XCTAssertTrue(app.buttons["Material, 50 loaded"].waitForExistence(timeout: 30))
        app.buttons["Material, 50 loaded"].tap()
        app.buttons["Change sample access shortly"].tap()
        XCTAssertTrue(app.staticTexts["Showing previously loaded items. Refresh to update."].waitForExistence(timeout: 20))
        app.buttons["Load more items"].tap()
        XCTAssertTrue(app.staticTexts["51 items"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Showing previously loaded items. Refresh to update."].exists)
    }

    func testDelayedListCanBeRefreshedAfterAuthorityRenewal() {
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "price-book", "--paper-preview-pricebook-long", "--paper-preview-pricebook-authority", "--paper-preview-pricebook-renew", "--paper-preview-pricebook-delayed"]
        app.launch()
        let change = app.buttons["Change sample access shortly"]
        XCTAssertTrue(change.waitForExistence(timeout: 30))
        change.tap()
        let stale = app.staticTexts["Showing previously loaded items. Refresh to update."]
        if stale.waitForExistence(timeout: 12) { app.buttons["Refresh"].tap() }
        let updated = app.staticTexts["Updated PEX rings."]
        XCTAssertTrue(updated.waitForExistence(timeout: 25))
        sleep(5) // Let the deliberately delayed old response complete.
        XCTAssertTrue(updated.exists)
        XCTAssertFalse(app.staticTexts["PEX copper crimp ring pack: 1-in."].exists)
    }

    func testWorkspaceSwitchRetiresOpenLocalDetail() {
        assertAuthorityChangeRetiresDetail(switchWorkspace: true)
    }

    /// A foreground or reconnect check that finds the same authority leaves the list and an open
    /// item as they were: no stale banner, the detail stays open.
    func testIdenticalRecheckKeepsListAndOpenLocalDetail() {
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "price-book", "--paper-preview-pricebook-long", "--paper-preview-pricebook-authority", "--paper-preview-pricebook-recheck", "--paper-preview-pricebook-from-detail"]
        app.launch()
        let title = app.staticTexts["PEX copper crimp ring pack: 1-in."]
        XCTAssertTrue(title.waitForExistence(timeout: 30))
        scheduleSampleAccessChange(in: app)
        title.tap()
        let details = app.staticTexts["PEX copper crimp ring pack: 1-in. Ten rings for matching-size PEX; tool calibration remains required."]
        XCTAssertTrue(details.waitForExistence(timeout: 5))
        // The check lands five seconds after the detail opens; the detail must outlast it.
        XCTAssertFalse(details.waitForNonExistence(timeout: 12), "An identical check must not close the open item")
        XCTAssertTrue(app.buttons["Done"].exists)
        XCTAssertFalse(app.staticTexts["Showing previously loaded items. Refresh to update."].exists)
    }

    /// Taps "Change sample access shortly" until the app says the change is scheduled. With
    /// `--paper-preview-pricebook-from-detail` the change waits for the open item, so a tap the
    /// simulator cancelled leaves nothing on screen: the item stays open and the test would blame the
    /// app. On 9dec164 (run 48058521430, shard 6) the item stayed open 15 s past the change while the
    /// app sat idle, on a tree that passed whole in run 48038441368. The app ignores a second tap once
    /// one is scheduled, so a retry never schedules two changes.
    private func scheduleSampleAccessChange(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let change = app.buttons["Change sample access shortly"]
        let scheduled = NSPredicate(format: "value == %@", "Scheduled")
        for _ in 0..<2 {
            change.tap()
            let landed = XCTNSPredicateExpectation(predicate: scheduled, object: change)
            if XCTWaiter.wait(for: [landed], timeout: 3) == .completed { return }
        }
        XCTFail("The sample access change was never scheduled", file: file, line: line)
    }

    private func assertAuthorityChangeRetiresDetail(switchWorkspace: Bool) {
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "price-book", "--paper-preview-pricebook-long", "--paper-preview-pricebook-authority", "--paper-preview-pricebook-from-detail"]
        if switchWorkspace { app.launchArguments.append("--paper-preview-pricebook-switch") }
        app.launch()
        let title = app.staticTexts["PEX copper crimp ring pack: 1-in."]
        XCTAssertTrue(title.waitForExistence(timeout: 30))
        scheduleSampleAccessChange(in: app)
        title.tap()
        let details = app.staticTexts["PEX copper crimp ring pack: 1-in. Ten rings for matching-size PEX; tool calibration remains required."]
        XCTAssertTrue(details.waitForExistence(timeout: 5))
        XCTAssertTrue(details.waitForNonExistence(timeout: 20))
        XCTAssertFalse(app.buttons["Done"].exists, "The old detail sheet must not remain blocking")
        if !switchWorkspace { XCTAssertFalse(title.exists, "A revoked list must not keep showing prior items") }
    }
}
