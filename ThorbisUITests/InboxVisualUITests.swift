import XCTest

@MainActor
final class InboxVisualUITests: XCTestCase {
    func testCompanyWithoutNoticesDoesNotBlameTheRole() {
        let app = XCUIApplication()
        // The default preview has job.view, but the company does not have job_booking_notices.
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "notifications", "-thorbis.appearance", "light"]
        app.launch()
        let heading = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Notices aren’t available for this company")).firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["notifications-mark-read"].exists)
        XCTAssertFalse(app.staticTexts["All caught up"].exists)
        XCTAssertFalse(app.staticTexts["Ask your office for access to job notices."].exists)
    }

    func testEmptyPageWithUnreadNoticesOffersRecovery() {
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "notifications", "--paper-preview-role", "tech",
                               "--paper-preview-empty", "-thorbis.appearance", "dark"]
        app.launch()
        let hint = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Pull down to check again.")).firstMatch
        XCTAssertTrue(hint.waitForExistence(timeout: 20))
        XCTAssertFalse(app.staticTexts["No notices yet"].exists)
        XCTAssertFalse(app.staticTexts["All caught up"].exists)
    }

    func testRecentNoticesRetainUnreadFilterAndOpenTheirJob() {
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "inbox", "--paper-preview-inbox-day-groups", "-thorbis.appearance", "dark"]
        app.launch()
        XCTAssertTrue(app.staticTexts.matching(identifier: "inbox-day-heading").firstMatch.waitForExistence(timeout: 20))
        // Paper 49N: one "Recent" card; each row carries its own day, and a bad date shows none.
        XCTAssertEqual(app.staticTexts.matching(identifier: "inbox-day-heading").firstMatch.label, "Recent")
        // "Recent" is drawn over the on-device sample texts first; the job notices land after their fetch.
        let invalid = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "A visit with an invalid date")).firstMatch
        XCTAssertTrue(invalid.waitForExistence(timeout: 20))
        XCTAssertFalse(invalid.label.contains("not-a-date"))
        let notice = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "A visit is ready", "Unread")).firstMatch
        XCTAssertTrue(notice.exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Inbox grouped by received date"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        // Unread is a chip in the one row under the search field.
        let unreadOnly = app.buttons["inbox-filter-unread"]
        XCTAssertTrue(unreadOnly.waitForExistence(timeout: 5))
        unreadOnly.tap()
        XCTAssertTrue(unreadOnly.isSelected)
        XCTAssertTrue(notice.exists)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "A visit was updated")).firstMatch.waitForNonExistence(timeout: 5))
        notice.tap()
        XCTAssertTrue(app.buttons["job-customer-link"].waitForExistence(timeout: 15))
    }

    func testUnreadNoticeNamesItsStateAndOpensItsJob() {
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "inbox"]
        app.launch()
        let notice = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "A visit is ready", "Unread")).firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 20))
        notice.tap()
        XCTAssertTrue(app.buttons["job-customer-link"].waitForExistence(timeout: 15))
    }
}
