import XCTest

/// The iPhone bottom bar (Paper 18A), run with `--paper-preview-nav bottom`: the design preview
/// otherwise keeps the sidebar so the drawer tests stay valid.
@MainActor
final class TabBarUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        try skipOnTablet(because: "iPad keeps its sidebar")
    }

    private func launch(_ screen: String, role: String = "tech", extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-nav", "bottom", "--paper-preview-screen", screen,
                               "--paper-preview-role", role] + extra
        app.launch()
        return app
    }

    /// The list builds rows as they scroll in: swipe until the row is there and tappable.
    private func reveal(_ element: XCUIElement, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<6 where !(element.exists && element.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(element.waitForExistence(timeout: 5), "Found \(element)", file: file, line: line)
    }

    /// Every slot names itself (icon only on screen, the word for VoiceOver), sits in the pill in
    /// equal slots at least 56 tall, and is wholly on screen.
    private func assertLabelledSlots(_ app: XCUIApplication, _ words: [String: String],
                                     file: StaticString = #filePath, line: UInt = #line) {
        let screen = app.windows.firstMatch.frame
        var widths: [CGFloat] = []
        for (id, word) in words {
            let item = tab(app, id)
            XCTAssertEqual(item.label, word, "Tab \(id) says \(word)", file: file, line: line)
            XCTAssertTrue(item.isHittable, "\(id) is visible", file: file, line: line)
            XCTAssertGreaterThanOrEqual(item.frame.height, 56, file: file, line: line)
            XCTAssertGreaterThanOrEqual(item.frame.width, 44, file: file, line: line)
            XCTAssertTrue(screen.contains(item.frame), "\(id) is fully on screen", file: file, line: line)
            widths.append(item.frame.width)
        }
        // The pill fills the gap between Search and Settings, with an 8pt gap and 4pt inset per side.
        let search = app.buttons["bar-search"].frame
        let settings = app.buttons["bar-account"].frame
        XCTAssertEqual(search.minX - screen.minX, 12, accuracy: 1, file: file, line: line)
        XCTAssertEqual(screen.maxX - settings.maxX, 12, accuracy: 1, file: file, line: line)
        for button in [search, settings] {
            XCTAssertEqual(button.width, 48, accuracy: 1, file: file, line: line)
            XCTAssertEqual(button.height, 48, accuracy: 1, file: file, line: line)
        }
        let expected = (settings.minX - search.maxX - 2 * (8 + 4)) / CGFloat(words.count)
        for width in widths { XCTAssertEqual(width, expected, accuracy: 2, "Equal full-width slots", file: file, line: line) }
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func tab(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.buttons["tabbar-\(id)"] }

    private func assertTabs(_ app: XCUIApplication, _ ids: [String], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(tab(app, "more").waitForExistence(timeout: 30), "The bar shows", file: file, line: line)
        for id in ids { XCTAssertTrue(tab(app, id).exists, "Tab \(id)", file: file, line: line) }
        let all = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tabbar-'"))
        XCTAssertEqual(all.count, ids.count + 1, "Only the role's places and More", file: file, line: line)
        XCTAssertFalse(app.buttons["drawer-menu"].exists, "No menu circle while the bar is on", file: file, line: line)
        // Shopify's layout: Search on the left of the pill, the account on its right, level with it.
        let search = app.buttons["bar-search"], account = app.buttons["bar-account"], menu = tab(app, "more")
        XCTAssertTrue(search.isHittable && account.isHittable, "Search and the account flank the pill", file: file, line: line)
        XCTAssertLessThan(search.frame.maxX, tab(app, ids[0]).frame.minX, file: file, line: line)
        XCTAssertGreaterThan(account.frame.minX, menu.frame.maxX, file: file, line: line)
        XCTAssertEqual(search.frame.midY, menu.frame.midY, accuracy: 1, file: file, line: line)
        XCTAssertEqual(account.frame.midY, menu.frame.midY, accuracy: 1, file: file, line: line)
    }

    func testTechnicianTabs() {
        let app = launch("my-day")
        assertTabs(app, ["schedule", "jobs", "customers"])
        XCTAssertTrue(tab(app, "schedule").isSelected)
        assertLabelledSlots(app, ["schedule": "Schedule", "jobs": "Work", "customers": "Customers", "more": "Menu"])
        attach(app, "default-text")
        tab(app, "jobs").tap()
        XCTAssertTrue(tab(app, "jobs").waitForSelected())
    }

    func testOfficeTabs() {
        let app = launch("my-day", role: "office", extra: ["--paper-preview-no-messaging"])
        assertTabs(app, ["home", "schedule", "jobs", "customers"])
        assertLabelledSlots(app, ["home": "Today", "schedule": "Schedule", "jobs": "Work", "customers": "Customers", "more": "Menu"])
        tab(app, "more").tap()
        XCTAssertTrue(app.buttons["drawer-money"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["drawer-notifications"].exists)
        XCTAssertFalse(app.buttons["drawer-inbox"].exists)
        XCTAssertFalse(app.buttons["drawer-drafts"].exists)
    }

    func testOwnerTabs() {
        let app = launch("schedule", role: "owner")
        assertTabs(app, ["home", "schedule", "jobs", "money"])
        XCTAssertTrue(tab(app, "home").isSelected, "Owners open on their Dashboard")
        assertLabelledSlots(app, ["home": "Today", "schedule": "Schedule", "jobs": "Work", "money": "Money", "more": "Menu"])
    }

    func testFirstWorkspaceOpensTodayWithCreateInsteadOfGuidedSetup() {
        continueAfterFailure = false
        let app = launch("schedule", role: "owner", extra: ["--paper-preview-first-visit", "--paper-preview-no-messaging"])
        XCTAssertTrue(app.staticTexts["What are we doing today?"].waitForExistence(timeout: 20))
        XCTAssertTrue(tab(app, "home").isSelected)
        let create = app.buttons["header-create"]
        XCTAssertTrue(create.isHittable)
        attach(app, "first-workspace")
        create.tap()
        for action in ["New job", "New estimate", "New customer"] {
            XCTAssertTrue(app.buttons[action].firstMatch.waitForExistence(timeout: 6), action)
        }
    }

    func testMoreOpensTheDrawer() {
        let app = launch("my-day")
        XCTAssertTrue(tab(app, "more").waitForExistence(timeout: 30))
        tab(app, "more").tap()
        XCTAssertTrue(app.buttons["drawer-search"].waitForExistence(timeout: 5), "More opens the full menu")
        attach(app, "drawer-from-more")
        XCTAssertTrue(app.buttons["drawer-timeClock"].exists)
        // A place from the drawer that is not a tab lights More.
        reveal(app.drawerRow("timeClock"), in: app)
        app.drawerRow("timeClock").tap()
        XCTAssertTrue(app.staticTexts["timeclock-root"].waitForExistence(timeout: 10))
        XCTAssertTrue(tab(app, "more").waitForSelected())
    }

    func testBarHidesOnAPushedJobAndReturnsAtTheRoot() {
        let app = launch("job")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label == 'Back'")).firstMatch.waitForExistence(timeout: 30))
        XCTAssertFalse(tab(app, "more").exists, "No bar over the job page")
        app.buttons.matching(NSPredicate(format: "label == 'Back'")).firstMatch.tap()
        XCTAssertTrue(tab(app, "more").waitForExistence(timeout: 10), "The bar is back at the root")
    }

    func testBarHidesWhileASheetIsUp() {
        let app = launch("create-menu")
        XCTAssertTrue(app.staticTexts["Create"].waitForExistence(timeout: 30))
        XCTAssertFalse(tab(app, "more").exists, "No bar under the create menu")
        // A sheet a place opens itself (Jobs' display and filters) covers the bar too.
        app.terminate()
        // Exercise a real tap instead of racing the timed preview against app launch.
        let filters = launch("jobs")
        // The launch tab can appear before Jobs has finished laying out its controls.
        let filter = filters.buttons["Filter jobs"]
        XCTAssertTrue(filter.waitForExistence(timeout: 30))
        let menu = tab(filters, "more")
        XCTAssertTrue(menu.waitForHittable(timeout: 10))
        filter.tap()
        let showJobs = filters.buttons["jobs-filter-show"]
        XCTAssertTrue(showJobs.waitForHittable(timeout: 10), "The Jobs filter sheet opened")
        XCTAssertFalse(menu.exists && menu.isHittable, "The bar is not reachable under the sheet")
        showJobs.tap()
        XCTAssertTrue(menu.waitForHittable(timeout: 10), "Dismissing the sheet restores the bar")
    }

    func testRetappingTheActiveTabReturnsToTheTop() {
        let app = launch("my-day")
        let title = app.staticTexts["schedule-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 30))
        for _ in 0..<3 { app.swipeUp() }
        tab(app, "schedule").tap()
        XCTAssertTrue(title.waitForHittable(timeout: 5), "Back at the top of Schedule")
        // From a pushed page Back is the way out; the bar is not there to re-tap.
        tab(app, "jobs").tap()
        XCTAssertTrue(tab(app, "jobs").waitForSelected())
    }

    func testSettingSwitchesToTheSidebarAndBack() {
        let app = launch("customize-menu")
        let row = app.buttons["menu-navigation"]
        XCTAssertTrue(app.buttons["start-automatic"].waitForExistence(timeout: 30))
        reveal(row, in: app)
        XCTAssertEqual(row.value as? String, "Bottom bar")
        attach(app, "menu-and-start-screen-navigation-row")
        row.tap()
        let sidebar = app.buttons["navigation-sidebar"]
        XCTAssertTrue(sidebar.waitForExistence(timeout: 5))
        attach(app, "navigation-choice")
        sidebar.tap()
        XCTAssertTrue(sidebar.isSelected)
        // Back to the place: the menu circle returns and the bar is gone.
        let back = app.buttons.matching(NSPredicate(format: "label == 'Back'")).firstMatch
        back.tap()
        reveal(row, in: app)
        XCTAssertEqual(row.value as? String, "Sidebar")
        app.buttons.matching(NSPredicate(format: "label == 'Back'")).firstMatch.tap()
        XCTAssertTrue(app.drawerMenu.waitForExistence(timeout: 10), "Sidebar: the menu circle is back")
        XCTAssertFalse(tab(app, "more").exists)
        // And back to the bar from Settings › Menu and start screen.
        app.openSettingsFromDrawer()
        let menu = app.buttons["settings-menu"]
        reveal(menu, in: app)
        menu.tap()
        XCTAssertTrue(app.buttons["start-automatic"].waitForExistence(timeout: 10))
        reveal(row, in: app)
        row.tap()
        app.buttons["navigation-bottomBar"].tap()
        XCTAssertTrue(app.buttons["navigation-bottomBar"].isSelected)
    }

    func testSearchAndAccountButtonsOpenSearchAndSettings() {
        let app = launch("my-day")
        XCTAssertTrue(app.buttons["bar-account"].waitForExistence(timeout: 30))
        XCTAssertEqual(app.buttons["bar-search"].label, "Search")
        XCTAssertEqual(app.buttons["bar-account"].label, "Settings")
        tapBarButton("bar-account", in: app)
        XCTAssertTrue(app.buttons["settings-menu"].waitForExistence(timeout: 10), "The account button opens Settings")
        attach(app, "settings-from-account")
        app.terminate()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
        let again = launch("my-day")
        openSearchFromBar(again)
        attach(again, "search-from-bar")
    }

    func testSearchOpensWhileTheScheduleIsStillLoading() {
        openSearchFromBar(launch("my-day", extra: ["--paper-preview-hold-lists"]))
    }

    private func openSearchFromBar(_ app: XCUIApplication) {
        tapBarButton("bar-search", in: app)
        XCTAssertTrue(app.searchField.waitForExistence(timeout: 10), "Search opens with its field")
        XCTAssertTrue(app.thorbisWaitToReach(app.searchField, timeout: 5), "The search field accepts a tap")
        XCTAssertTrue(app.buttons["Close search"].exists, "The phone opened the Search route")
    }

    private func tapBarButton(_ identifier: String, in app: XCUIApplication) {
        // A round button can enter the accessibility tree before the launch layout settles.
        // Wait for the selected root and a reachable, steady circle. Deliver exactly one tap.
        XCTAssertTrue(tab(app, "schedule").waitForSelected(timeout: 30))
        XCTAssertTrue(app.thorbisWaitToReach(app.buttons[identifier], timeout: 10))
        thorbisTapStableButton(app, identifier)
    }

    func testLargestTextKeepsEverySlotTappable() {
        let app = launch("my-day", extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        assertTabs(app, ["schedule", "jobs", "customers"])
        for id in ["schedule", "jobs", "customers", "more"] {
            let item = tab(app, id)
            XCTAssertTrue(item.isHittable, "\(id) can be tapped")
            XCTAssertGreaterThanOrEqual(item.frame.height, 56)
            XCTAssertGreaterThanOrEqual(item.frame.width, 44)
        }
        attach(app, "largest-text")
        let bar = tab(app, "more").frame
        XCTAssertLessThanOrEqual(bar.maxX, app.windows.firstMatch.frame.maxX, "The bar fits the screen")
        tab(app, "customers").tap()
        XCTAssertTrue(tab(app, "customers").waitForSelected())
    }
}

private extension XCUIElement {
    func waitForSelected(timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if exists && isSelected { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return false
    }

    func waitForHittable(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            // XCTest cannot compute an activation point for a newly inserted zero-size view.
            if exists, !frame.isEmpty, isHittable { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return false
    }
}
