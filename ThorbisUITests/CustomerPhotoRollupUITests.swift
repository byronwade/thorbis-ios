import XCTest

@MainActor
final class CustomerPhotoRollupUITests: XCTestCase {
    func testCustomerDocumentsKeepJobIdentityAndUnavailableFilesClosed() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "customer-records", "--paper-preview-customer-document-rollup"]
        app.launch()
        XCTAssertTrue(app.buttons["customer-document-00000000-0000-4000-8000-000000031777"].waitForExistence(timeout: 20))
        let pending = app.buttons["customer-document-00000000-0000-4000-8000-000000031779"]
        for _ in 0..<25 where !pending.exists { app.swipeUp() }
        XCTAssertTrue(pending.waitForExistence(timeout: 20))
        XCTAssertFalse(pending.isEnabled)
        XCTAssertTrue(pending.label.contains("File is not ready yet"))
        let failed = app.buttons["customer-document-00000000-0000-4000-8000-000000031780"]
        XCTAssertTrue(failed.waitForExistence(timeout: 10))
        XCTAssertFalse(failed.isEnabled)
        XCTAssertTrue(failed.label.contains("File is not ready yet"))
        let other = app.buttons["customer-document-00000000-0000-4000-8000-000000031778"]
        for _ in 0..<25 where !other.isHittable { app.swipeUp() }
        XCTAssertTrue(other.waitForExistence(timeout: 20)); XCTAssertTrue(other.isHittable)
        other.tap()
        assertJobFile(app, from: other, title: "Drain report", excluding: "Service report")
    }
    func testCustomerDocumentOpensItsJobFile() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "customer-records", "--paper-preview-customer-document-rollup"]
        app.launch()
        let file = app.buttons["customer-document-00000000-0000-4000-8000-000000031777"]
        XCTAssertTrue(file.waitForExistence(timeout: 20))
        for _ in 0..<25 where !file.isHittable { app.swipeUp() }
        XCTAssertTrue(file.waitForExistence(timeout: 20))
        XCTAssertTrue(file.isHittable)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Customer document link"; shot.lifetime = .keepAlways; add(shot)
        file.tap()
        assertJobFile(app, from: file, title: "Service report", excluding: "Drain report")
    }
    func testCustomerDocumentOpensAtLargestText() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "customer-records", "--paper-preview-customer-document-rollup", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let file = app.buttons["customer-document-00000000-0000-4000-8000-000000031777"]
        XCTAssertTrue(file.waitForExistence(timeout: 20))
        for _ in 0..<25 where !file.isHittable { app.swipeUp() }
        XCTAssertTrue(file.waitForExistence(timeout: 20))
        XCTAssertTrue(file.isHittable)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Customer document link largest text"; shot.lifetime = .keepAlways; add(shot)
        file.tap()
        assertJobFile(app, from: file, title: "Service report", excluding: "Drain report")
    }

    private func assertJobFile(_ app: XCUIApplication, from row: XCUIElement, title: String, excluding other: String,
                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(app.navigationBars["File"].waitForExistence(timeout: 15), file: file, line: line)
        // The navigation title can arrive while the outgoing records page still exposes both captions.
        // Wait for that page to leave, then check both names on the file itself.
        XCTAssertTrue(row.waitForNonExistence(timeout: 10), "The records list is still showing", file: file, line: line)
        XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 10), file: file, line: line)
        XCTAssertFalse(app.staticTexts[other].exists, "Opened a different job’s file", file: file, line: line)
    }

    func testLongJobTitleWrapsAndOpensItsJob() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "customer-records", "--paper-preview-customer-photo-rollup", "--paper-preview-customer-long-job"]
        app.launch()
        let job = app.buttons.matching(identifier: "customer-records-job-00000000-0000-4000-8000-000000002214").firstMatch
        XCTAssertTrue(job.waitForExistence(timeout: 20))
        for _ in 0..<30 where !job.isHittable { app.swipeUp() }
        XCTAssertTrue(job.waitForExistence(timeout: 20))
        XCTAssertTrue(job.label.contains("Air conditioning is not cooling the upstairs rooms after several hours of running"))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Long customer record job title"; screenshot.lifetime = .keepAlways; add(screenshot)
        job.tap()
        XCTAssertTrue(app.buttons["job-section-money"].waitForExistence(timeout: 15))
    }
    func testPhotoGroupJobLinkAtLargestText() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "customer-records", "--paper-preview-customer-photo-rollup", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let job = app.buttons.matching(identifier: "customer-records-job-00000000-0000-4000-8000-000000002214").firstMatch
        XCTAssertTrue(job.waitForExistence(timeout: 20))
        for _ in 0..<30 where !job.isHittable { app.swipeUp() }
        for _ in 0..<20 where !job.isHittable { app.swipeUp() }
        XCTAssertTrue(job.waitForExistence(timeout: 20))
        XCTAssertTrue(job.isHittable)
        XCTAssertGreaterThanOrEqual(job.frame.height, 44)
        for _ in 0..<10 where job.frame.minY < app.frame.height * 0.2 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
                .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)))
        }
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Customer photo group job navigation largest text"; screenshot.lifetime = .keepAlways; add(screenshot)
        XCTAssertGreaterThanOrEqual(job.frame.minY, app.frame.height * 0.2)
        XCTAssertLessThanOrEqual(job.frame.maxY, app.frame.height * 0.95)
        job.tap()
        XCTAssertTrue(app.buttons["job-section-chooser"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["AC not cooling"].waitForExistence(timeout: 10))
    }
    func testSecondPhotoGroupOpensItsOwnJob() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "customer-records", "--paper-preview-customer-photo-rollup"]
        app.launch()
        XCTAssertTrue(photosHeading(count: 35, in: app).waitForExistence(timeout: 20))
        let job = app.buttons.matching(identifier: "customer-records-job-00000000-0000-4000-8000-000000002201").firstMatch
        for _ in 0..<30 where !job.isHittable { app.swipeUp() }
        for _ in 0..<30 where !job.isHittable { app.swipeUp() }
        XCTAssertTrue(job.exists && job.isHittable)
        XCTAssertTrue(job.label.contains("Drain cleaning"), job.label)
        job.tap()
        XCTAssertTrue(app.buttons["job-section-money"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Drain cleaning"].waitForExistence(timeout: 10))
    }
    func testPhotoGroupClearlyOpensItsJob() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "customer-records", "--paper-preview-customer-photo-rollup"]
        app.launch()
        XCTAssertTrue(photosHeading(count: 35, in: app).waitForExistence(timeout: 20))
        let job = app.buttons.matching(identifier: "customer-records-job-00000000-0000-4000-8000-000000002214").firstMatch
        for _ in 0..<30 where !job.isHittable { app.swipeUp() }
        XCTAssertTrue(job.waitForExistence(timeout: 20))
        XCTAssertTrue(job.label.contains("AC not cooling"), job.label)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Customer photo group job navigation"; screenshot.lifetime = .keepAlways; add(screenshot)
        job.tap()
        XCTAssertTrue(app.buttons["job-section-money"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["AC not cooling"].waitForExistence(timeout: 10))
    }
    /// The customer page pins its New job commit at the bottom (#203). A photo partly under it still
    /// reads as hittable, but a tap at its centre lands on the bar, so scroll in short drags until the
    /// photo sits between the header and the bar, then let the scroll settle.
    private func bringClearOfNewJob(_ photo: XCUIElement, in app: XCUIApplication) {
        let newJob = app.buttons["customer-new-job-action"]
        for _ in 0..<40 where !photo.isHittable || (newJob.exists && photo.frame.maxY > newJob.frame.minY - 8) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
                .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)))
        }
        _ = XCTWaiter.wait(for: [XCTestExpectation(description: "scroll settles")], timeout: 1)
    }

    /// Paper v2: the section label and its count read as one heading ("Photos, 35").
    private func photosHeading(count: Int, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "Photos", "\(count)")).firstMatch
    }

    func testCustomerPhotosShowBothJobsAndOpenTheCorrectJobPhoto() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "customer-records",
                               "--paper-preview-customer-photo-rollup"]
        app.launch()
        XCTAssertTrue(photosHeading(count: 35, in: app).waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["AC not cooling"].exists)
        let first = app.buttons["customer-photo-00000000-0000-4000-8000-000000031000"]
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        bringClearOfNewJob(first, in: app)
        XCTAssertTrue(first.isHittable)
        first.tap()
        XCTAssertTrue(app.navigationBars["Photo"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["AC photo 1"].waitForExistence(timeout: 10))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Customer job photo detail"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        // Pushed screens show the drawer's menu circle before Back (#210): go back by name.
        app.navigationBars["Photo"].buttons["Back"].tap()
        let second = app.buttons["customer-photo-00000000-0000-4000-8000-000000032000"]
        bringClearOfNewJob(second, in: app)
        XCTAssertTrue(second.isHittable, "The second job's photos remain reachable")
        XCTAssertTrue(app.staticTexts["Drain cleaning"].exists)
        second.tap()
        XCTAssertTrue(app.navigationBars["Photo"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Drain photo 1"].waitForExistence(timeout: 10))
    }
    func testMixedHistoricalPhotosCountOnceAndOpenAuthorizedLegacyPhoto() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "customer-records",
                               "--paper-preview-mixed-photo-rollup"]
        app.launch()
        XCTAssertTrue(photosHeading(count: 35, in: app).waitForExistence(timeout: 20))
        let historical = app.buttons["customer-legacy-photo-00000000-0000-4000-8000-000000033001"]
        bringClearOfNewJob(historical, in: app)
        XCTAssertTrue(historical.isHittable, "The second job's historical photo is reachable")
        historical.tap()
        XCTAssertTrue(app.navigationBars["Photo"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.images["customer-legacy-image-loaded"].waitForExistence(timeout: 15),
                      "The historical photo must load through its authorized job route")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Historical customer job photo"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
