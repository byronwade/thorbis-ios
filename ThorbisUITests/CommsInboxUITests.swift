import XCTest

/// The Inbox preview: narrow Messages with its chips (and the "…" menu's rarer lenses), open a
/// caller's thread; and save a text as a draft (it never sends).
@MainActor
final class CommsInboxUITests: XCTestCase {
    /// Paper 48N keeps Call and Text on the customer page; Email lives in the ⋯ menu.
    private func openCustomerEmail(_ app: XCUIApplication) {
        let actions = app.buttons["Customer actions"].firstMatch
        XCTAssertTrue(actions.waitForExistence(timeout: 20)); actions.tap()
        let email = app.buttons["Email"].firstMatch
        XCTAssertTrue(email.waitForExistence(timeout: 10)); email.tap()
    }
    func testFailedDiscardKeepsSingleDraftOpen() {
        continueAfterFailure = false
        let app = launch(["--paper-preview-inbox-storage-failure", "--paper-preview-email-single-draft"])
        let thread = app.buttons["inbox-local-t-preview-email"]
        XCTAssertTrue(thread.waitForExistence(timeout: 20), app.debugDescription); thread.tap()
        let options = app.buttons["Options for this email"].firstMatch
        XCTAssertTrue(options.waitForExistence(timeout: 10)); options.tap()
        let discard = app.buttons["Discard draft"]
        XCTAssertTrue(discard.waitForExistence(timeout: 10)); discard.tap()
        XCTAssertTrue(options.waitForExistence(timeout: 10), "A failed discard must not close the draft")
        XCTAssertTrue(app.staticTexts["inbox-thread-storage-error"].waitForExistence(timeout: 10))
    }

    func testStartingNewTextWhenStorageBlockedExplainsFailure() {
        continueAfterFailure = false
        let app = launch(["--paper-preview-inbox-section", "texts", "--paper-preview-inbox-storage-failure", "--paper-preview-inbox-force-blocked"])
        let compose = app.buttons["New text"].firstMatch
        XCTAssertTrue(compose.waitForExistence(timeout: 20), app.debugDescription); compose.tap()
        let phone = app.textFields["inbox-new-text-phone"]
        XCTAssertTrue(phone.waitForExistence(timeout: 10)); phone.tap(); phone.typeText("5550100999")
        app.buttons["Start text"].tap()
        XCTAssertTrue(app.staticTexts["inbox-new-text-storage-error"].waitForExistence(timeout: 10))
        XCTAssertTrue((phone.value as? String)?.contains("5550100999") == true)
    }

    func testSuccessfulDiscardClosesSingleDraft() {
        continueAfterFailure = false
        let app = launch(["--paper-preview-email-single-draft"])
        let thread = app.buttons["inbox-local-t-preview-email"]
        XCTAssertTrue(thread.waitForExistence(timeout: 20), app.debugDescription); thread.tap()
        let options = app.buttons["Options for this email"].firstMatch
        XCTAssertTrue(options.waitForExistence(timeout: 10)); options.tap()
        let discard = app.buttons["Discard draft"]
        XCTAssertTrue(discard.waitForExistence(timeout: 10)); discard.tap()
        XCTAssertTrue(options.waitForNonExistence(timeout: 10), "A successfully discarded last draft should close")
        XCTAssertFalse(thread.exists)
    }

    func testBlockedStoreStillOpensExistingTextForRecovery() {
        continueAfterFailure = false
        let app = launch(["--paper-preview-inbox-section", "texts", "--paper-preview-inbox-storage-failure", "--paper-preview-inbox-force-blocked"])
        let compose = app.buttons["New text"].firstMatch
        XCTAssertTrue(compose.waitForExistence(timeout: 20), app.debugDescription); compose.tap()
        let phone = app.textFields["inbox-new-text-phone"]
        XCTAssertTrue(phone.waitForExistence(timeout: 10)); phone.tap(); phone.typeText("5550100144")
        app.buttons["Start text"].tap()
        let field = app.descendants(matching: .any)["inbox-text-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        XCTAssertTrue((field.value as? String)?.contains("Unsaved preview text") == true)
    }

    func testFirstWriteFailureOpensUnsavedTextWithRecoveryWarning() {
        continueAfterFailure = false
        let app = launch(["--paper-preview-inbox-section", "texts", "--paper-preview-inbox-storage-failure"])
        let compose = app.buttons["New text"].firstMatch
        XCTAssertTrue(compose.waitForExistence(timeout: 20), app.debugDescription); compose.tap()
        let phone = app.textFields["inbox-new-text-phone"]
        XCTAssertTrue(phone.waitForExistence(timeout: 10)); phone.tap(); phone.typeText("5550100999")
        app.buttons["Start text"].tap()
        let field = app.descendants(matching: .any)["inbox-text-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["inbox-text-storage-error"].waitForExistence(timeout: 10))
        field.tap(); field.typeText("Keep these words")
        XCTAssertTrue((field.value as? String)?.contains("Keep these words") == true)
        XCTAssertTrue(app.buttons["inbox-text-copy-unsaved"].exists)
    }

    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "inbox"] + extra
        app.launch()
        return app
    }

    /// The shared confirm card (Paper P4). It is modal, so XCTest reports it as an alert, not an
    /// "other" element; the composer's own Save draft stays behind its cover.
    private func confirmCard(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "thorbis-confirm").firstMatch
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Turns on one of Messages' filter chips and waits until it reads as chosen.
    @discardableResult
    private func pick(_ app: XCUIApplication, _ name: String) -> XCUIElement {
        let chip = app.buttons["inbox-filter-\(name)"]
        XCTAssertTrue(chip.waitForExistence(timeout: 20), app.debugDescription)
        chip.tap()
        expectation(for: NSPredicate(format: "selected == true"), evaluatedWith: chip)
        waitForExpectations(timeout: 10)
        return chip
    }

    /// Opens the header's "…" and taps the row whose words begin with `row`.
    private func more(_ app: XCUIApplication, _ row: String) {
        let menu = app.buttons["inbox-more-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 20), app.debugDescription)
        menu.tap()
        let item = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND identifier != %@", row, "inbox-more-menu")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.thorbisWaitToReach(item, timeout: 5), app.debugDescription)
        item.tap()
        _ = item.waitForNonExistence(timeout: 5)
    }

    private func row(_ app: XCUIApplication, _ identifier: String) -> XCUIElement { app.buttons[identifier] }
    private var callThread: String { "inbox-call-call-thread-5550100100" }
    private var noticeRows: NSPredicate { NSPredicate(format: "identifier BEGINSWITH %@", "inbox-row-") }

    // MARK: Chips

    /// One row of six chips, All on by default and one on at a time; each narrows the one list.
    func testEachChipFiltersTheList() {
        continueAfterFailure = false
        let app = launch()
        let names = ["all", "unread", "calls", "texts", "email", "drafts"]
        for name in names { XCTAssertTrue(app.buttons["inbox-filter-\(name)"].waitForExistence(timeout: 20), name) }
        XCTAssertFalse(app.buttons["inbox-section-menu"].exists, "The old filter menu is gone")
        XCTAssertTrue(app.buttons["inbox-filter-all"].isSelected)
        XCTAssertTrue(row(app, callThread).waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(row(app, "inbox-local-t-preview-text").exists)
        XCTAssertTrue(row(app, "inbox-local-t-preview-email").exists)
        XCTAssertTrue(app.buttons.matching(noticeRows).firstMatch.waitForExistence(timeout: 15), "All carries the job notices too")

        pick(app, "unread")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "A visit is ready")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "A visit was updated")).firstMatch.exists)
        XCTAssertFalse(row(app, "inbox-local-t-preview-email").exists, "The read email is not unread")

        pick(app, "calls")
        XCTAssertTrue(row(app, callThread).waitForExistence(timeout: 5))
        XCTAssertFalse(row(app, "inbox-local-t-preview-text").exists)
        XCTAssertFalse(app.buttons.matching(noticeRows).firstMatch.exists, "Calls shows no job notices")

        pick(app, "texts")
        XCTAssertTrue(row(app, "inbox-local-t-preview-text").waitForExistence(timeout: 5))
        XCTAssertFalse(row(app, "inbox-local-t-preview-email").exists)
        XCTAssertFalse(row(app, callThread).exists)

        pick(app, "email")
        XCTAssertTrue(row(app, "inbox-local-t-preview-email").waitForExistence(timeout: 5))
        XCTAssertFalse(row(app, "inbox-local-t-preview-text").exists)
        XCTAssertFalse(row(app, callThread).exists)

        let chosen = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND selected == true", "inbox-filter-"))
        XCTAssertEqual(chosen.count, 1, "One chip is on at a time")
        pick(app, "all")
        XCTAssertTrue(row(app, callThread).waitForExistence(timeout: 5))
        attach(app, "Messages chips")
    }

    /// Drafts lists the conversations holding a draft saved on this phone, and says so on the row.
    func testDraftsChipShowsLocalDrafts() {
        continueAfterFailure = false
        let app = launch()
        XCTAssertTrue(row(app, callThread).waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.buttons.matching(noticeRows).firstMatch.waitForExistence(timeout: 15), app.debugDescription)
        pick(app, "drafts")
        let text = row(app, "inbox-local-t-preview-text")
        XCTAssertTrue(text.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(text.label.contains("Draft:"), text.label)
        XCTAssertFalse(row(app, "inbox-local-t-preview-email").exists, "A queued email is not a draft")
        XCTAssertFalse(row(app, callThread).exists, "Calls are never drafts")
        XCTAssertFalse(app.buttons.matching(noticeRows).firstMatch.exists)
    }

    /// Mark all read lives in the header's "…" and acknowledges the job notices.
    func testMarkAllReadFromTheMoreMenu() {
        continueAfterFailure = false
        let app = launch()
        XCTAssertTrue(app.buttons.matching(noticeRows).firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        more(app, "Mark all notices read")
        // The sample server refuses the write, and this banner is its answer. Before it lands the
        // list is simply unchanged, so the filter and the notices are read after it.
        XCTAssertTrue(app.staticTexts["Sample data cannot be changed. No request was sent to a server."].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["inbox-filter-all"].isSelected, "Marking read does not change the filter")
        XCTAssertTrue(app.buttons.matching(noticeRows).firstMatch.waitForExistence(timeout: 10), "The notices stay listed")
    }

    /// The rarer lenses from the old menu stay one tap behind "…"; while one is on no chip is lit,
    /// and its chip in the search field goes back to All.
    func testMoreMenuKeepsFoldersAndQuickFiltersReachable() {
        continueAfterFailure = false
        let app = launch()
        XCTAssertTrue(row(app, callThread).waitForExistence(timeout: 20), app.debugDescription)
        more(app, "Sent")
        XCTAssertTrue(row(app, "inbox-local-t-preview-email").waitForExistence(timeout: 10), "The queued email is in Sent")
        XCTAssertTrue(row(app, callThread).waitForNonExistence(timeout: 10))
        XCTAssertFalse(app.buttons["inbox-filter-all"].isSelected, "No chip is lit while a \"…\" lens is on")
        let clear = app.buttons["Clear filter Sent"]
        XCTAssertTrue(clear.exists); clear.tap()
        expectation(for: NSPredicate(format: "selected == true"), evaluatedWith: app.buttons["inbox-filter-all"])
        waitForExpectations(timeout: 10)
        XCTAssertTrue(row(app, callThread).waitForExistence(timeout: 5))
        for lens in ["Needs reply", "Starred", "Archive", "Bin"] {
            more(app, lens)
            XCTAssertTrue(app.buttons["Clear filter \(lens)"].waitForExistence(timeout: 5), lens)
        }
    }

    /// The chip is the place's own state, as the old menu's was: opening a conversation and coming
    /// back keeps it (a fresh launch starts at All).
    func testChipHoldsAfterOpeningAConversation() {
        continueAfterFailure = false
        let app = launch()
        let calls = pick(app, "calls")
        let thread = row(app, callThread)
        XCTAssertTrue(thread.waitForExistence(timeout: 15)); thread.tap()
        // VoiceOver reads direction, timestamp and duration as one element.
        let inbound = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Inbound, ")).firstMatch
        XCTAssertTrue(inbound.waitForExistence(timeout: 10), app.debugDescription)
        let back = app.navigationBars.buttons.firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5)); back.tap()
        XCTAssertTrue(calls.waitForExistence(timeout: 10))
        XCTAssertTrue(calls.isSelected, "Calls is still on after coming back")
        XCTAssertFalse(app.buttons["inbox-filter-all"].isSelected)
    }

    func testCustomerEmailOpensPreaddressedThorbisComposer() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "customer"]
        app.launch()
        openCustomerEmail(app)
        let to = app.textFields["inbox-mail-to"]
        XCTAssertTrue(to.waitForExistence(timeout: 10))
        XCTAssertEqual(to.value as? String, "danielle@example.invalid")
        XCTAssertTrue(app.buttons["Send with Mail"].exists)
        XCTAssertTrue(app.buttons["Save draft"].exists)
    }

    func testJobEmailOpensPreaddressedInboxComposer() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "job"]
        app.launch()
        // Owner 2026-11-21: the Share circle's rows moved into More; Email customer is a row there.
        let share = app.buttons["Job actions"]
        XCTAssertTrue(share.waitForExistence(timeout: 20)); share.tap()
        let email = app.buttons["Email customer"]
        XCTAssertTrue(email.waitForExistence(timeout: 10)); email.tap()
        let to = app.textFields["inbox-mail-to"]
        XCTAssertTrue(to.waitForExistence(timeout: 10))
        XCTAssertEqual(to.value as? String, "danielle@example.invalid")
        XCTAssertEqual(app.textFields["inbox-mail-subject"].value as? String, "AC not cooling")
    }

    func testContactEmailOpensPreaddressedInboxComposer() {
        continueAfterFailure = false
        let app = XCUIApplication()
        // Paper 27: the customer page is a hub; its contacts sit on Contacts and details.
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "customer-details"]
        app.launch()
        let actions = app.buttons["Contact actions for Danielle Marlowe"]
        XCTAssertTrue(actions.waitForExistence(timeout: 20))
        for _ in 0..<8 where !actions.isHittable { app.swipeUp() }
        XCTAssertTrue(actions.isHittable); actions.tap()
        let email = app.buttons["Email"].firstMatch
        XCTAssertTrue(email.waitForExistence(timeout: 10)); email.tap()
        let to = app.textFields["inbox-mail-to"]
        XCTAssertTrue(to.waitForExistence(timeout: 10))
        XCTAssertEqual(to.value as? String, "danielle@example.invalid")
    }

    func testReplacingSessionClosesCustomerEmailComposer() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "customer", "--paper-preview-email-session-replace"]
        app.launch()
        openCustomerEmail(app)
        let body = app.textFields["inbox-mail-body"]
        XCTAssertTrue(body.waitForExistence(timeout: 10)); body.tap(); body.typeText("Private customer details")
        let replace = app.buttons["inbox-mail-replace-session"]
        for _ in 0..<6 where !replace.isHittable { app.swipeDown() }
        XCTAssertTrue(replace.isHittable); replace.tap()
        XCTAssertTrue(body.waitForNonExistence(timeout: 15))
        XCTAssertFalse(app.staticTexts["Private customer details"].exists)
        openCustomerEmail(app)
        let recover = app.buttons["Restore email draft"]
        XCTAssertTrue(recover.waitForExistence(timeout: 10)); recover.tap()
        let recoveredBody = app.textFields["inbox-mail-body"]
        XCTAssertTrue(recoveredBody.waitForExistence(timeout: 10))
        XCTAssertEqual(recoveredBody.value as? String, "Private customer details")
    }

    func testCustomerEmailDraftSurvivesAppTermination() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "customer", "--paper-preview-email-recovery-namespace", UUID().uuidString]
        app.launch()
        openCustomerEmail(app)
        let body = app.textFields["inbox-mail-body"]
        XCTAssertTrue(body.waitForExistence(timeout: 10)); body.tap(); body.typeText("Unfinished job note")
        // The recovery copy is written in the same setter that updates the field, so the field
        // showing every typed letter means the copy holds them too. typeText can return before
        // the last keystrokes reach the binding; terminating then kept "Unfinished job " (run 48195577535).
        let typed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Unfinished job note"), object: body)
        XCTAssertEqual(XCTWaiter.wait(for: [typed], timeout: 5), .completed, "Every typed letter must reach the draft before the app is killed")
        app.terminate(); app.launch()
        openCustomerEmail(app)
        let restore = app.buttons["Restore email draft"]
        XCTAssertTrue(restore.waitForExistence(timeout: 10)); restore.tap()
        XCTAssertTrue(body.waitForExistence(timeout: 10))
        XCTAssertEqual(body.value as? String, "Unfinished job note")
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Discard changes"].waitForExistence(timeout: 5)); app.buttons["Discard changes"].tap()
    }

    func testEmailRecoveryWriteFailureIsVisible() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "customer", "--paper-preview-email-recovery-write-fails"]
        app.launch(); openCustomerEmail(app)
        let body = app.textFields["inbox-mail-body"]
        XCTAssertTrue(body.waitForExistence(timeout: 10)); body.tap(); body.typeText("Draft")
        XCTAssertTrue(app.staticTexts["This draft could not be protected. Copy it before leaving this screen."].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Copy email"].exists)
    }

    func testEmailRecoveryLoadFailureBlocksEditing() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "customer", "--paper-preview-email-recovery-load-fails"]
        app.launch(); openCustomerEmail(app)
        let to = app.textFields["inbox-mail-to"]
        XCTAssertTrue(to.waitForExistence(timeout: 10)); XCTAssertFalse(to.isEnabled)
        XCTAssertTrue(app.buttons["Retry recovery"].exists)
        XCTAssertFalse(app.buttons["Send with Mail"].isEnabled)
    }

    func testEmailRecoveryCleanupFailurePreventsDuplicateSave() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--paper-preview", "--paper-preview-screen", "customer", "--paper-preview-email-recovery-remove-fails"]
        app.launch(); openCustomerEmail(app)
        let body = app.textFields["inbox-mail-body"]
        XCTAssertTrue(body.waitForExistence(timeout: 10)); body.tap(); body.typeText("Draft")
        let save = app.buttons["Save draft"]
        for _ in 0..<6 where !save.isHittable { app.swipeUp() }
        XCTAssertTrue(save.isHittable); save.tap()
        XCTAssertTrue(app.buttons["Close saved email"].waitForExistence(timeout: 10))
        XCTAssertFalse(save.isEnabled)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Your email was saved")).firstMatch.exists)
    }

    func testSendWithMailPreservesFieldsAndReturnsToDraft() {
        continueAfterFailure = false
        let app = launch(["--paper-preview-inbox-section", "email", "--paper-preview-mail-handoff-test"])
        let compose = app.buttons["New email"].firstMatch
        XCTAssertTrue(compose.waitForExistence(timeout: 20), app.debugDescription)
        compose.tap()
        let to = app.textFields["inbox-mail-to"]
        XCTAssertTrue(to.waitForExistence(timeout: 10)); to.tap(); to.typeText("customer@example.com")
        app.buttons["Add Cc or Bcc"].tap()
        let cc = app.textFields["inbox-mail-cc"]; XCTAssertTrue(cc.waitForExistence(timeout: 5)); cc.tap(); cc.typeText("copy@example.com")
        let bcc = app.textFields["inbox-mail-bcc"]; bcc.tap(); bcc.typeText("private@example.com")
        let subject = app.textFields["inbox-mail-subject"]; subject.tap(); subject.typeText("Visit")
        let body = app.textFields["inbox-mail-body"]; body.tap(); body.typeText("Please review")
        let send = app.buttons["Send with Mail"]
        for _ in 0..<6 where !send.isHittable { app.swipeUp() }
        XCTAssertTrue(send.isHittable && send.isEnabled); send.tap()
        XCTAssertTrue(app.staticTexts["mail-handoff-preview"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["mail-handoff-to"].label, "customer@example.com")
        XCTAssertEqual(app.staticTexts["mail-handoff-cc"].label, "copy@example.com")
        XCTAssertEqual(app.staticTexts["mail-handoff-bcc"].label, "private@example.com")
        XCTAssertEqual(app.staticTexts["mail-handoff-subject"].label, "Visit")
        XCTAssertEqual(app.staticTexts["mail-handoff-body"].label, "Please review")
        app.buttons["Close Mail preview"].tap()
        XCTAssertTrue(body.waitForExistence(timeout: 10))
        XCTAssertEqual(body.value as? String, "Please review")
        XCTAssertFalse(app.staticTexts["Sent"].exists)
    }

    func testSwitchToCallsAndOpenACallersThread() {
        let app = launch()
        pick(app, "calls")
        let thread = app.buttons["inbox-call-call-thread-5550100100"]
        XCTAssertTrue(thread.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(thread.label.contains("2 calls"), thread.label)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "inbox-row-")).firstMatch.exists,
                       "Calls shows no job notices")
        attach(app, "Inbox calls")
        thread.tap()
        // VoiceOver reads direction, timestamp and duration as one element.
        let inbound = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Inbound, ")).firstMatch
        XCTAssertTrue(inbound.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["inbox-play-00000000-0000-4000-8000-000000009702"].exists, "The answered call has a play control")
        XCTAssertTrue(app.buttons["inbox-link-job-00000000-0000-4000-8000-000000009702"].exists, "Office can change the linked job")
        attach(app, "Call thread")
    }

    func testATextIsSavedAsADraftNotSent() {
        let app = launch(["--paper-preview-inbox-thread", "text"])
        XCTAssertTrue(app.descendants(matching: .any)["inbox-text-field"].waitForExistence(timeout: 20), app.debugDescription)
        let field = app.textViews["inbox-text-field"].exists ? app.textViews["inbox-text-field"] : app.textFields["inbox-text-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 20), app.debugDescription)
        field.tap()
        field.typeText("Running about ten minutes behind")
        XCTAssertTrue(app.staticTexts["32 characters · 1 SMS"].waitForExistence(timeout: 5))
        app.buttons["inbox-save-draft"].tap()
        XCTAssertTrue(app.staticTexts["Running about ten minutes behind"].waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(app.staticTexts.matching(NSPredicate(format: "label == %@", "Draft")).count, 1)
        XCTAssertFalse(app.staticTexts["Sent"].exists)
        attach(app, "Text draft saved")
    }

    func testTextStorageFailureKeepsWordsVisibleAndOffersCopy() {
        let app = launch(["--paper-preview-inbox-thread", "text", "--paper-preview-inbox-storage-failure"])
        let field = app.descendants(matching: .any)["inbox-text-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 20), app.debugDescription)
        field.tap()
        field.typeText("Keep this text")
        XCTAssertTrue(app.staticTexts["inbox-text-storage-error"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["inbox-text-copy-unsaved"].exists)
        XCTAssertTrue((field.value as? String)?.contains("Keep this text") == true)
        app.buttons["inbox-save-draft"].tap()
        XCTAssertTrue((field.value as? String)?.contains("Keep this text") == true)
        XCTAssertFalse(app.staticTexts["Sent"].exists)
    }

    func testCannedReplyFailureKeepsInputsAndOffersCopy() {
        continueAfterFailure = false
        let app = launch(["--paper-preview-inbox-thread", "text", "--paper-preview-inbox-storage-failure"])
        let field = app.descendants(matching: .any)["inbox-text-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 20), app.debugDescription)
        field.tap(); field.typeText("Unsaved text")
        XCTAssertTrue(app.staticTexts["inbox-text-storage-error"].waitForExistence(timeout: 10))
        app.buttons["inbox-canned"].tap()
        let manage = app.buttons["Manage canned replies"]
        XCTAssertTrue(manage.waitForExistence(timeout: 10)); manage.tap()
        let name = app.descendants(matching: .any)["inbox-canned-name"]
        let reply = app.descendants(matching: .any)["inbox-canned-reply"]
        XCTAssertTrue(name.waitForExistence(timeout: 10)); name.tap(); name.typeText("Visit")
        XCTAssertTrue(reply.exists); reply.tap(); reply.typeText("Keep these words")
        app.buttons["Save reply"].tap()
        XCTAssertEqual(name.value as? String, "Visit")
        XCTAssertTrue((reply.value as? String)?.contains("Keep these words") == true)
        XCTAssertTrue(app.staticTexts["inbox-canned-storage-error"].exists)
        XCTAssertTrue(app.buttons["inbox-canned-copy-unsaved"].exists)
    }

    func testFailedArchiveKeepsUnsavedTextOnScreen() {
        continueAfterFailure = false
        let app = launch(["--paper-preview-inbox-thread", "text", "--paper-preview-inbox-storage-failure"])
        let field = app.descendants(matching: .any)["inbox-text-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 20), app.debugDescription)
        field.tap(); field.typeText("Keep this text")
        XCTAssertTrue(app.staticTexts["inbox-text-storage-error"].waitForExistence(timeout: 10))
        app.buttons["inbox-thread-menu"].tap()
        let archive = app.buttons["Archive"]
        XCTAssertTrue(archive.waitForExistence(timeout: 10)); archive.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 10), "A failed archive must not close the only recoverable copy")
        XCTAssertTrue((field.value as? String)?.contains("Keep this text") == true)
    }

    func testFreshArchiveWriteFailureKeepsConversationOpen() {
        continueAfterFailure = false
        let app = launch(["--paper-preview-inbox-thread", "text", "--paper-preview-inbox-storage-failure", "--paper-preview-inbox-read-text"])
        let field = app.descendants(matching: .any)["inbox-text-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertFalse(app.staticTexts["inbox-text-storage-error"].exists, "The write must fail on Archive, not while opening the thread")
        app.buttons["inbox-thread-menu"].tap()
        let archive = app.buttons["Archive"]
        XCTAssertTrue(archive.waitForExistence(timeout: 10)); archive.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 10), "A failed archive must keep the conversation open")
        XCTAssertTrue(app.staticTexts["inbox-text-storage-error"].waitForExistence(timeout: 10))
    }

    func testEmailArchiveFailureShowsStorageWarning() {
        continueAfterFailure = false
        let app = launch(["--paper-preview-inbox-thread", "email", "--paper-preview-inbox-storage-failure", "--paper-preview-inbox-long-thread"])
        let menu = app.buttons["inbox-thread-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 20), app.debugDescription)
        menu.tap()
        let archive = app.buttons["Archive"]
        XCTAssertTrue(archive.waitForExistence(timeout: 10)); archive.tap()
        let warning = app.staticTexts["inbox-thread-storage-error"]
        XCTAssertTrue(warning.waitForExistence(timeout: 10))
        app.swipeUp()
        XCTAssertTrue(warning.isHittable, "Recovery remains visible while reading a long thread")
        XCTAssertTrue(warning.label.contains("restarting the app"))
    }

    func testCallArchiveFailureShowsStorageWarning() {
        continueAfterFailure = false
        let app = launch(["--paper-preview-inbox-storage-failure"])
        pick(app, "calls")
        let thread = app.buttons["inbox-call-call-thread-5550100100"]
        XCTAssertTrue(thread.waitForExistence(timeout: 15)); thread.tap()
        let menu = app.buttons["inbox-thread-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10)); menu.tap()
        let archive = app.buttons["Archive"]
        XCTAssertTrue(archive.waitForExistence(timeout: 10)); archive.tap()
        let warning = app.staticTexts["inbox-thread-storage-error"]
        XCTAssertTrue(warning.waitForExistence(timeout: 10))
        app.swipeUp()
        XCTAssertTrue(warning.isHittable, "Recovery remains visible while reading a long call")
        XCTAssertTrue(warning.label.contains("restarting the app"))
    }

    func testEmailCloseProtectsChangesAndSavesDraft() {
        let app = launch(["--paper-preview-inbox-section", "email"])
        let compose = app.buttons["New email"].firstMatch
        XCTAssertTrue(compose.waitForExistence(timeout: 20))
        compose.tap()
        let to = app.textFields["inbox-mail-to"]
        XCTAssertTrue(to.waitForExistence(timeout: 10))
        let body = app.textViews["inbox-mail-body"].exists ? app.textViews["inbox-mail-body"] : app.textFields["inbox-mail-body"]
        XCTAssertTrue(body.waitForExistence(timeout: 5))
        body.tap()
        body.typeText("Checking your appointment")
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Save this draft on your device or discard your changes."].waitForExistence(timeout: 5))
        app.buttons["Keep editing"].tap()
        to.tap()
        to.typeText("customer@example.com")
        XCTAssertTrue(app.buttons["inbox-mail-send"].exists)
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Keep editing"].waitForExistence(timeout: 5))
        app.buttons["Keep editing"].tap()
        XCTAssertTrue(to.exists)
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Keep editing"].waitForExistence(timeout: 5))
        let save = confirmCard(app).buttons["Save draft"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        XCTAssertTrue(app.staticTexts["Draft"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Sent"].exists)
    }

    func testSaveEmailDraftBeforeAddingRecipient() {
        let app = launch(["--paper-preview-inbox-section", "email"])
        let compose = app.buttons["New email"].firstMatch
        XCTAssertTrue(compose.waitForExistence(timeout: 20))
        compose.tap()
        let body = app.textFields["inbox-mail-body"]
        XCTAssertTrue(body.waitForExistence(timeout: 10))
        body.tap()
        body.typeText("Scope of work")
        XCTAssertFalse(app.buttons["inbox-mail-send"].isEnabled)
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Keep editing"].waitForExistence(timeout: 5))
        confirmCard(app).buttons["Save draft"].tap()
        XCTAssertTrue(app.staticTexts["Scope of work"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Draft"].firstMatch.exists)
        let options = app.buttons["Options for this email"].firstMatch
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        options.tap()
        let edit = app.buttons["Edit draft"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()
        let recipient = app.textFields["inbox-mail-to"]
        XCTAssertTrue(recipient.waitForExistence(timeout: 5))
        recipient.tap()
        recipient.typeText("customer@example.com")
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Keep editing"].waitForExistence(timeout: 5))
        confirmCard(app).buttons["Save draft"].tap()
        XCTAssertTrue(app.staticTexts["customer@example.com"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Sent"].exists)
    }

    func testReplyDraftSurvivesDragAndDiscardedEdits() {
        let app = launch(["--paper-preview-inbox-thread", "email"])
        let reply = app.buttons["inbox-email-reply"]
        XCTAssertTrue(reply.waitForExistence(timeout: 20), app.debugDescription)
        reply.tap()
        let field = app.textFields["inbox-mail-body"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("Original reply")
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Keep editing"].waitForExistence(timeout: 5))
        app.buttons["Keep editing"].tap()
        let grabber = app.buttons["Sheet Grabber"].firstMatch
        XCTAssertTrue(grabber.waitForExistence(timeout: 5))
        grabber.swipeDown()
        XCTAssertTrue(field.exists, "Dragging must not dismiss unsaved reply")
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Keep editing"].waitForExistence(timeout: 5))
        confirmCard(app).buttons["Save draft"].tap()
        XCTAssertTrue(app.staticTexts["Original reply"].waitForExistence(timeout: 10))
        let options = app.buttons["Options for this email"].firstMatch
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        options.tap()
        let edit = app.buttons["Edit draft"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(" changed")
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Discard changes"].waitForExistence(timeout: 5))
        app.buttons["Discard changes"].tap()
        XCTAssertTrue(app.staticTexts["Original reply"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Original reply changed"].exists)
    }

    func testInvalidatingSessionClosesDirtyComposer() {
        let app = launch(["--paper-preview-inbox-section", "email", "--paper-preview-invalidate-inbox"])
        let compose = app.buttons["New email"].firstMatch
        XCTAssertTrue(compose.waitForExistence(timeout: 20))
        compose.tap()
        let body = app.textFields["inbox-mail-body"]
        XCTAssertTrue(body.waitForExistence(timeout: 10))
        body.tap()
        body.typeText("Private unsaved details")
        XCTAssertEqual(body.value as? String, "Private unsaved details")
        let invalidate = app.buttons["inbox-test-invalidate"]
        XCTAssertTrue(invalidate.exists)
        invalidate.tap()
        XCTAssertTrue(body.waitForNonExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Private unsaved details"].exists)
    }

    func testDeletedDraftCanBeRecoveredAsNewLocalDraft() {
        let app = launch(["--paper-preview-inbox-section", "email", "--paper-preview-conflict-inbox"])
        let compose = app.buttons["New email"].firstMatch
        XCTAssertTrue(compose.waitForExistence(timeout: 20))
        compose.tap()
        let to = app.textFields["inbox-mail-to"]
        XCTAssertTrue(to.waitForExistence(timeout: 10))
        to.tap()
        to.typeText("customer@example.com")
        let body = app.textFields["inbox-mail-body"]
        body.tap()
        body.typeText("Original")
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Keep editing"].waitForExistence(timeout: 5))
        confirmCard(app).buttons["Save draft"].tap()
        XCTAssertTrue(app.staticTexts["Original"].waitForExistence(timeout: 10))
        app.buttons["Options for this email"].firstMatch.tap()
        let edit = app.buttons["Edit draft"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()
        XCTAssertTrue(body.waitForExistence(timeout: 5))
        body.tap()
        body.typeText(" revised")
        let remove = app.buttons["inbox-test-conflict"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        remove.tap()
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Keep editing"].waitForExistence(timeout: 5))
        confirmCard(app).buttons["Save draft"].tap()
        let copy = app.buttons["inbox-mail-save-copy"]
        XCTAssertTrue(copy.waitForExistence(timeout: 10), app.debugDescription)
        copy.tap()
        let recovered = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Original", "revised")).firstMatch
        XCTAssertTrue(recovered.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Sent"].exists)
    }

    func testEmailStorageFailureKeepsTextAndPreventsBlindRetry() {
        let app = launch(["--paper-preview-inbox-section", "email", "--paper-preview-inbox-storage-failure"])
        let compose = app.buttons["New email"].firstMatch
        XCTAssertTrue(compose.waitForExistence(timeout: 20))
        compose.tap()
        let to = app.textFields["inbox-mail-to"]
        XCTAssertTrue(to.waitForExistence(timeout: 10))
        to.tap()
        to.typeText("customer@example.com")
        let body = app.textFields["inbox-mail-body"]
        body.tap()
        body.typeText("Keep these details")
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Keep editing"].waitForExistence(timeout: 5))
        confirmCard(app).buttons["Save draft"].tap()
        let copy = app.buttons["inbox-mail-copy-text"]
        XCTAssertTrue(copy.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(body.exists)
        XCTAssertTrue((body.value as? String)?.contains("Keep these details") ?? false)
        XCTAssertFalse(app.buttons["inbox-mail-send"].isEnabled)
    }

    /// New text and New email open with the first field ready to type.
    func testComposeSheetsFocusTheirFirstField() {
        for (section, pencil, field) in [("texts", "New text", "inbox-new-text-phone"), ("email", "New email", "inbox-mail-to")] {
            let app = launch(["--paper-preview-inbox-section", section])
            let button = app.buttons[pencil].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 20), app.debugDescription)
            button.tap()
            let input = app.textFields[field]
            XCTAssertTrue(input.waitForExistence(timeout: 10), app.debugDescription)
            expectation(for: NSPredicate(format: "hasKeyboardFocus == true"), evaluatedWith: input)
            waitForExpectations(timeout: 5)
            app.terminate()
        }
    }
}
