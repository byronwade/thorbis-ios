import XCTest

/// Commits are never pre-disabled (pressed early, they say what's missing under the field), and
/// anchored popovers low on the screen grow up into the room above them instead of squeezing below.
@MainActor
final class CommitAndMenuDirectionUITests: XCTestCase {
    // MARK: Commits

    func testPriceBookCommitIsPressableAndSaysWhatIsMissing() {
        continueAfterFailure = false
        let app = launchPriceBookEditor()
        let commit = app.buttons["price-book-item-commit"]
        XCTAssertTrue(commit.waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(commit.isEnabled, "Add is never pre-disabled")
        commit.tap()
        XCTAssertTrue(fieldProblem(app, "Add the name customers see").waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(fieldProblem(app, "Add a price, like 125.00.").exists, app.debugDescription)
        attach(app, "Price book commit pressed blank")
    }

    func testEquipmentCommitIsPressableAndSaysWhatIsMissing() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "equipment-editor"]
        app.launch()
        let commit = app.buttons["equipment-commit"]
        XCTAssertTrue(commit.waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(commit.isEnabled, "Add equipment is never pre-disabled")
        commit.tap()
        XCTAssertTrue(fieldProblem(app, "Say what it is").waitForExistence(timeout: 5), app.debugDescription)
        attach(app, "Equipment commit pressed blank")
    }

    /// The error under a field (Paper 09A): one element, `field-problem`, read as "Error: <message>".
    private func fieldProblem(_ app: XCUIApplication, _ message: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "field-problem")
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Error: \(message)")).firstMatch
    }

    // MARK: Popover direction

    /// Kind in the price book editor (Paper v2 34A moved it up the page; Taxable is a switch now):
    /// a select in the lower half opens its menu upward; wherever it sits, every row stays on screen.
    func testLowerHalfSelectsOpenUpward() {
        continueAfterFailure = false
        let app = launchPriceBookEditor()
        XCTAssertTrue(app.switches["price-book-item-taxable"].waitForExistence(timeout: 30), app.debugDescription)
        for (label, option) in [("Kind,", "Material")] {
            let select = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
            XCTAssertTrue(select.waitForExistence(timeout: 30), app.debugDescription)
            // The editor is a sheet that slides up; its controls exist from the first frame of the slide.
            var lastFrame = CGRect.null
            let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                let now = select.frame
                defer { lastFrame = now }
                return now == lastFrame
            }, object: select)
            // Each sample re-reads the whole screen, which takes seconds on a busy runner; two that agree need room.
            XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 20), .completed, "The editor sheet settles before Kind is measured: \(select.frame)")
            let lowerHalf = select.frame.midY > app.windows.firstMatch.frame.midY
            select.tap()
            // Paper's price book also has a category tab with this name behind the sheet.
            let row = app.thorbisFrontButton(matching: NSPredicate(format: "label == %@", option))
            if lowerHalf {
                assertMenuRow(row, opensAbove: select, in: app)
            } else {
                XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
                XCTAssertTrue(app.windows.firstMatch.frame.contains(row.frame), "\(option) must be fully on screen")
            }
            attach(app, "\(label.dropLast()) menu open")
            row.tap()
            XCTAssertTrue(row.waitForNonExistence(timeout: 5))
        }
    }

    /// The invite's Role row opens the role sheet (Paper 14B), fully on screen.
    func testInviteRoleSelectStaysOnScreen() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "team", "--paper-preview-sheet", "team-invite"]
        app.launch()
        let select = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Role,")).firstMatch
        XCTAssertTrue(select.waitForExistence(timeout: 30), app.debugDescription)
        // The email field takes focus as the sheet appears; open the select once its keyboard is up
        // (the iPad's form sheet takes longer to present, so the keyboard can arrive after a quick tap).
        let up = Date().addingTimeInterval(5)
        while !app.keyboardShowing && Date() < up { usleep(200_000) }
        select.tap()
        // Paper 14B: the roles open as their own sheet ("Office" is the office manager).
        let row = app.buttons["role-picker-office_manager"]
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.thorbisWaitToReach(row, timeout: 5), app.debugDescription)
        XCTAssertTrue(app.windows.firstMatch.frame.contains(row.frame), "\(row.frame)")
        // The email field has focus on appear; opening the select puts the keyboard away so the
        // menu's last rows aren't hidden behind it.
        XCTAssertTrue(app.waitForKeyboardToHide(timeout: 5), "The keyboard goes away when the role sheet opens")
        attach(app, "Role menu open")
    }

    func testTeamKeepsFailedEmailAvailableToShareWithoutClaimingItWasSent() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "team", "--paper-preview-invite-recovery"]
        app.launch()
        let rows = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "repair@example.invalid"))
        let row = rows.firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        XCTAssertEqual(rows.count, 1, "Only the replacement invitation should remain")
        XCTAssertTrue(row.label.contains("Email not sent"))
        XCTAssertFalse(row.label.contains("Invite sent"))
        for _ in 0..<4 where !row.isHittable { app.swipeUp() }
        XCTAssertTrue(app.thorbisWaitToReach(row, timeout: 5))
        row.tap()
        XCTAssertTrue(app.staticTexts["Email not sent"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["share-team-invite"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["resend-team-invite"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Sent to"].exists)
    }

    func testAccountRequestShowsOnlyItsConfirmedStatusAndAnEmailOption() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "acct-delete", "--paper-preview-mail-handoff-test"]
        app.launch()
        let confirmed = app.staticTexts["account-deletion-pending"]
        XCTAssertTrue(confirmed.waitForExistence(timeout: 15))
        XCTAssertEqual(confirmed.label, "Thorbis received your request to delete this account.")
        let support = app.buttons["account-delete-support"]
        XCTAssertTrue(support.isHittable)
        XCTAssertEqual(support.label, "Email Thorbis support")
        XCTAssertFalse(app.secureTextFields.firstMatch.exists)
        XCTAssertFalse(app.buttons["account-delete-commit"].exists)
        XCTAssertFalse(app.sheets.firstMatch.exists, "Opening the screen does not start an email")
        support.tap()
        XCTAssertTrue(app.staticTexts["mail-handoff-preview"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["mail-handoff-to"].label, "hello@thorbis.com")
        XCTAssertEqual(app.staticTexts["mail-handoff-subject"].label, "Account deletion request")
        app.buttons["Close Mail preview"].tap()
        XCTAssertTrue(confirmed.waitForExistence(timeout: 5), "Dismissing the draft cannot change the account")
    }

    func testSetupOpensAnExpiredInviteForResendingWithoutSharingTheExpiredLink() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "onboard-wizard",
                               "--paper-preview-setup-step", "team", "--paper-preview-invite-recovery"]
        app.launch()
        let expired = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "tech@example.invalid")).firstMatch
        XCTAssertTrue(expired.waitForExistence(timeout: 20))
        XCTAssertTrue(expired.label.contains("Invite expired"))
        let failed = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "repair@example.invalid"))
        XCTAssertEqual(failed.count, 1)
        XCTAssertTrue(failed.firstMatch.label.contains("Email not sent"))
        XCTAssertTrue(app.thorbisWaitToReach(expired, timeout: 5))
        expired.tap()
        XCTAssertTrue(app.staticTexts["Invite expired"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["resend-team-invite"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["share-team-invite"].exists)
        XCTAssertTrue(app.buttons["Done"].isHittable)
    }

    /// A location row's ••• low on the customer page opens its menu upward.
    func testLowerRowOverflowMenuOpensUpward() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "customer", "--paper-preview-many-locations"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Danielle Marlowe"].waitForExistence(timeout: 30))
        // Paper v2 (48N): service locations live on the customer's Property page.
        let property = app.buttons["customer-hub-property"]
        XCTAssertTrue(property.waitForExistence(timeout: 30))
        for _ in 0..<8 where !property.isHittable { app.swipeUp() }
        property.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Options for ")).firstMatch
            .waitForExistence(timeout: 30), app.debugDescription)
        let window = app.windows.firstMatch.frame
        let newJob = app.buttons["customer-new-job-action"]
        let menus = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Options for "))
        func lowerMenu() -> XCUIElement? {
            let floor = newJob.exists ? newJob.frame.minY - 8 : window.maxY - 60
            return menus.allElementsBoundByIndex.first { $0.frame.midY > window.midY && $0.frame.maxY < floor && $0.isHittable }
        }
        for _ in 0..<20 where lowerMenu() == nil {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)))
        }
        guard let overflow = lowerMenu() else { return XCTFail("No location ••• in the lower half: \(app.debugDescription)") }
        overflow.tap()
        assertMenuRow(app.buttons["Edit location"], opensAbove: overflow, in: app)
        assertMenuRow(app.buttons["Remove location"], opensAbove: overflow, in: app)
        attach(app, "Location row menu open")
    }

    // MARK: Helpers

    private func launchPriceBookEditor() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "price-book", "--paper-preview-pricebook-admin",
                               "--paper-preview-sheet", "price-book-new"]
        app.launch()
        return app
    }

    private func assertMenuRow(_ row: XCUIElement, opensAbove anchor: XCUIElement, in app: XCUIApplication,
                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription, file: file, line: line)
        XCTAssertTrue(app.thorbisWaitToReach(row, timeout: 5), app.debugDescription)
        XCTAssertLessThanOrEqual(row.frame.maxY, anchor.frame.minY + 1,
                                 "\(row.label) should sit above its control: \(row.frame) vs \(anchor.frame)", file: file, line: line)
        XCTAssertTrue(app.windows.firstMatch.frame.contains(row.frame), "\(row.label) must be fully on screen", file: file, line: line)
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
