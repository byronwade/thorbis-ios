import XCTest

/// One search (the drawer's), one create (the header's + menu), and Schedule straight from a row.
@MainActor
final class JobListSearchUITests: XCTestCase {
    func testSavedViewsStayInReachBesideLargeScrollingJobFilters() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "jobs",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        app.launch()
        let manage = app.buttons["jobviews-manage"]
        XCTAssertTrue(manage.waitForExistence(timeout: 20))
        XCTAssertTrue(manage.isHittable, "Managing views shouldn't require finding the end of the list")
        let all = app.buttons["jobviews-builtin-All jobs"]
        all.tap()
        XCTAssertTrue(all.wait(for: \.isSelected, toEqual: true, timeout: 5))
        let chips = app.scrollViews["jobviews-chips"]
        chips.swipeLeft()
        XCTAssertTrue(manage.isHittable)
        XCTAssertTrue(app.buttons["On hold"].exists)
        manage.tap()
        XCTAssertTrue(app.staticTexts["Saved views"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "jobviews-row-")).firstMatch.exists)
    }

    func testBarSearchFindsJobsAndClosingRestoresTheBoard() {
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "jobs"]
        app.launch()
        // #354 keeps the dash with the word before it (a no-break space, "backup\u{00A0}— Petrov"), so the
        // row's title is matched by its words rather than by an exact ASCII-spaced string.
        let petrov = NSPredicate(format: "label BEGINSWITH %@ AND label ENDSWITH %@", "Kitchen sink backup", "— Petrov")
        XCTAssertTrue(app.staticTexts.matching(petrov).firstMatch.waitForExistence(timeout: 30))
        // The list keeps no search field of its own.
        XCTAssertFalse(app.textFields["Search title or job number"].exists)
        app.openSearch()
        // #186: the phone's floating field reads "Street, name, phone or number"; the iPad's search
        // sheet has its own field. Both are `search-field` and take the typing straight away.
        let field = app.searchField
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        if !app.usesTabletLayout { XCTAssertEqual(field.placeholderValue, "Search") }
        field.typeText("Kitchen")
        // Until the typing lands, both layouts show search's empty state (Recently viewed, Open
        // jobs), which lists both jobs; the first keyboard of a fresh simulator can deliver it
        // seconds after typeText returns, so the results are read once the field holds the words.
        let typed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Kitchen"), object: field)
        XCTAssertEqual(XCTWaiter.wait(for: [typed], timeout: 20), .completed,
                       "The search field reads \((field.value as? String) ?? "nothing"), expected Kitchen")
        // Each result is one button whose label combines street, title, customer, number and status.
        let kitchen = NSPredicate(format: "label CONTAINS %@", "Kitchen sink backup")
        let notCooling = NSPredicate(format: "label CONTAINS %@", "AC not cooling")
        if app.usesTabletLayout {
            // iPad search is a sheet over the columns (the Jobs list stays behind it).
            let results = app.scrollViews["search-results"]
            XCTAssertTrue(results.waitForExistence(timeout: 10))
            XCTAssertTrue(results.buttons.matching(kitchen).firstMatch.waitForExistence(timeout: 10))
            XCTAssertFalse(results.buttons.matching(notCooling).firstMatch.exists)
            app.buttons["Done"].tap()
        } else {
            // #214 made Search a pushed route: its results room is a scroll view.
            let results = app.scrollViews["bar-search-results"]
            XCTAssertTrue(results.waitForExistence(timeout: 10))
            XCTAssertTrue(results.buttons.matching(kitchen).firstMatch.waitForExistence(timeout: 10))
            XCTAssertFalse(results.buttons.matching(notCooling).firstMatch.exists)
            app.buttons["Close search"].tap()
        }
        XCTAssertTrue(app.staticTexts["AC not cooling"].waitForExistence(timeout: 10))
        app.buttons["Filter jobs"].tap()
        XCTAssertTrue(app.staticTexts["Sort by"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Filters"].exists)
    }

    /// Hardware keyboard: ⌘N opens New job from the scene's commands (no hidden buttons in the
    /// tree, so "New job" matches only the real ones).
    func testKeyboardCommandOpensNewJob() {
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "jobs"]
        app.launch()
        // The Jobs list's subtitle, on the phone layout and the iPad's list column alike. Later in
        // the day it adds "· 4 need attention" (the sample visits are past their times).
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "5 active")).firstMatch.waitForExistence(timeout: 30))
        XCTAssertFalse(app.buttons["New job"].exists, "No hidden shortcut button may be in the tree")
        XCTAssertTrue(app.pressShortcut("n", .command, expecting: app.descendants(matching: .any)["book-job-caller"], timeout: 10),
                      "⌘N opens New job")
    }

    func testPlusOpensCreateMenuAndNewJobStartsWithCustomer() {
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "jobs"]
        app.launch()
        let create = app.createButton
        XCTAssertTrue(create.waitForExistence(timeout: 30))
        XCTAssertEqual(create.label, "Create")
        create.tap()
        // The iPad's create menu names New job's shortcut after it ("New job, ⌘N").
        let newJob = app.buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", "New job", "New job,")).firstMatch
        XCTAssertTrue(newJob.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["New estimate"].exists)
        XCTAssertTrue(app.buttons["New customer"].exists)
        newJob.tap()
        // #176: New job is the Book a job sheet. Who's calling comes first and nothing books without them.
        let customer = app.descendants(matching: .any)["book-job-caller"]
        XCTAssertTrue(customer.waitForExistence(timeout: 10))
        let commit = app.buttons["book-job-commit"]
        XCTAssertTrue(commit.exists)
        // BookJobSheet keeps the action in a bottom inset below the caller field.
        XCTAssertTrue(app.thorbisWaitToReach(commit, timeout: 5))
        XCTAssertGreaterThanOrEqual(commit.frame.minY, customer.frame.maxY)
        assertMinimumTarget(commit.frame)
        // Since #216 the commit is never pre-disabled ("Don't lock the commit"): pressed without a
        // caller it books nothing, stays on the sheet and says what is missing under the caller.
        commit.tap()
        // Paper 09A: the error is one `field-problem` element read as "Error: <message>".
        let problem = app.descendants(matching: .any).matching(identifier: "field-problem")
            .matching(NSPredicate(format: "label == %@", "Error: Pick who's calling, or add them as a new customer.")).firstMatch
        XCTAssertTrue(problem.waitForExistence(timeout: 5))
        XCTAssertTrue(customer.exists)
        XCTAssertTrue(commit.exists)
    }

    func testOfficeFollowUpRestoresItsOriginalTimeWithoutBookingFromTheList() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "schedule-unscheduled",
                               "--paper-preview-role", "office", "--paper-preview-unconfirmed-follow-up"]
        app.launch()
        try XCTSkipIf(app.usesTabletLayout, "Follow-up review is in the phone Schedule list")
        let open = app.buttons["slotqueue-schedule-00000000-0000-4000-8000-00000000b001"]
        XCTAssertTrue(open.waitForExistence(timeout: 20))
        XCTAssertGreaterThanOrEqual(open.frame.height, 44)
        XCTAssertTrue(app.staticTexts["Follow-ups to review"].exists)
        XCTAssertTrue(app.staticTexts["Everyone · 2 jobs need a time"].exists)
        XCTAssertTrue(app.staticTexts["Unscheduled jobs"].exists)
        open.tap()
        let original = app.buttons["slotqueue-length-60"]
        let different = app.buttons["slotqueue-length-120"]
        let book = app.buttons["slotqueue-book"]
        XCTAssertTrue(book.waitForExistence(timeout: 10))
        for _ in 0..<4 where !original.isHittable { app.swipeUp() }
        XCTAssertGreaterThanOrEqual(original.frame.height, 44)
        original.tap()
        book.tap()
        let attempt = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "First attempt")).firstMatch
        XCTAssertTrue(attempt.waitForExistence(timeout: 10))
        XCTAssertTrue(original.isSelected)
        let restore = app.buttons["slotqueue-restore"]
        XCTAssertFalse(restore.exists)
        for _ in 0..<4 where !different.isHittable { app.swipeUp() }
        different.tap()
        XCTAssertTrue(restore.waitForExistence(timeout: 5))
        for _ in 0..<4 where !restore.isHittable { app.swipeDown() }
        XCTAssertTrue(restore.isHittable)
        XCTAssertGreaterThanOrEqual(restore.frame.height, 44)
        restore.tap()
        XCTAssertTrue(original.isSelected)
        XCTAssertFalse(restore.exists)
        XCTAssertTrue(book.isEnabled)
        let done = app.descendants(matching: .any)["slotqueue-done"]
        XCTAssertFalse(done.exists)
        book.tap()
        XCTAssertTrue(done.waitForExistence(timeout: 10))
        XCTAssertFalse(open.exists)
    }

    func testNoVisitKeepsTheFollowUpOnTheJob() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "schedule-unscheduled",
                               "--paper-preview-role", "office"]
        app.launch()
        try XCTSkipIf(app.usesTabletLayout, "Follow-up review is in the phone Schedule list")
        let open = app.buttons["slotqueue-schedule-00000000-0000-4000-8000-00000000b001"]
        XCTAssertTrue(open.waitForExistence(timeout: 20))
        open.tap()
        let close = app.buttons["slotqueue-no-visit"]
        XCTAssertTrue(close.waitForExistence(timeout: 15))
        for _ in 0..<4 where !close.isHittable { app.swipeUp() }
        XCTAssertTrue(close.isHittable)
        close.tap()
        let message = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "the open follow-up")).firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 10))
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(app.buttons["slotqueue-book"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["slotqueue-done"].exists)
    }

    func testFollowUpScheduleTargetsStayReachableAtLargestText() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "schedule-unscheduled",
                               "--paper-preview-role", "office", "-UIPreferredContentSizeCategoryName",
                               "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        try XCTSkipIf(app.usesTabletLayout, "Follow-up review is in the phone Schedule list")
        let open = app.buttons["slotqueue-schedule-00000000-0000-4000-8000-00000000b001"]
        XCTAssertTrue(open.waitForExistence(timeout: 20))
        for _ in 0..<4 where !open.isHittable { app.swipeUp() }
        XCTAssertTrue(open.isHittable)
        XCTAssertGreaterThanOrEqual(open.frame.height, 44)
        open.tap()
        let book = app.buttons["slotqueue-book"]
        XCTAssertTrue(book.waitForExistence(timeout: 10))
        let chip = app.buttons["slotqueue-length-60"]
        for _ in 0..<8 where !chip.isHittable { app.swipeUp() }
        XCTAssertTrue(chip.isHittable)
        XCTAssertGreaterThanOrEqual(chip.frame.height, 44)
        XCTAssertGreaterThanOrEqual(chip.frame.width, 44)
        XCTAssertLessThanOrEqual(chip.frame.maxX, app.frame.maxX)
        chip.tap()
        XCTAssertTrue(chip.isSelected)
        XCTAssertTrue(book.isHittable)
        XCTAssertGreaterThanOrEqual(book.frame.height, 44)
        XCTAssertFalse(app.buttons["slotqueue-restore"].exists)
    }

    func testUnscheduledRowOpensScheduleSheetDirectly() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "schedule-unscheduled"]
        app.launch()
        // iPad Schedule is today's day beside the job; jobs still waiting for a time are listed in
        // Jobs, whose rows carry the same Schedule button.
        if app.usesTabletLayout {
            app.openPlace("jobs")
            // The jobs column appears while the sidebar is still sliding away.
            // An unassigned visit is absent until the All jobs filter takes effect.
            let all = thorbisStableButton(app, "jobviews-builtin-All jobs")
            XCTAssertTrue(app.thorbisWaitToReach(all, timeout: 10), "All jobs is not reachable")
            all.tap()
            XCTAssertTrue(all.wait(for: \.isSelected, toEqual: true, timeout: 5), "All jobs must include unassigned visits")
        }
        let row = app.buttons["schedule-row-00000000-0000-4000-8000-000000002232"]
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        XCTAssertEqual(row.label, "Schedule Garbage disposal jammed — Alvarez")
        // Accessibility can report 43.99999999999994 for a 44-point hit target.
        // Allow only sub-nanopoint roundoff, well below a display pixel.
        XCTAssertGreaterThanOrEqual(row.frame.height, 44 - 1e-9)
        XCTAssertFalse(app.buttons["slotqueue-schedule-00000000-0000-4000-8000-00000000b001"].exists)
        row.tap()
        XCTAssertTrue(app.buttons["Save schedule"].waitForExistence(timeout: 10))
    }
}
