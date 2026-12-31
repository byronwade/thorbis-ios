import XCTest

/// Layout-aware navigation, so one test reads the same on iPhone and iPad.
///
/// The phone shows the drawer (`drawer-menu`, `drawer-<place>`, the header's `header-create`).
/// An iPad at regular width shows `TabletRoot`: a sidebar (`sidebar-<place>`, `sidebar-search`,
/// `sidebar-create`) that sits beside the columns from 1100pt wide and slides over them below,
/// where a top bar carries `sidebar-show`, `tablet-search` and `tablet-create`. Lists sit beside a
/// detail column, so picking a row selects into the detail rather than pushing.
extension XCUIApplication {
    /// iPad layout. The simulators run the app full screen, which is always regular width on iPad, so
    /// the idiom decides before anything is on screen (skips, launch arguments); the helpers below
    /// still find their controls by identifier, portrait or landscape.
    var usesTabletLayout: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// The place's create +: the header's on the phone, the top bar's or sidebar's on iPad.
    var createButton: XCUIElement {
        buttons.matching(NSPredicate(format: "identifier IN %@", ["header-create", "tablet-create", "sidebar-create"])).firstMatch
    }

    /// The search field on either layout (the phone's pushed Search, the iPad's search sheet).
    var searchField: XCUIElement { textFields["search-field"] }

    /// Whether a keyboard is on screen. On iPad a put-away keyboard can stay in the tree as a
    /// zero-height element at the screen's foot, so existence alone is not enough.
    var keyboardShowing: Bool {
        // No keyboard: hidden, at once. `snapshot()` of an element that is not there retries for
        // several seconds before it throws, so asking it first made every wait for a hidden
        // keyboard about 12 s slower (two reads per wait).
        if keyboards.count == 0 { return false }
        // One snapshot, read once. Asking `exists` and then `frame` raced the keyboard going away
        // (a Done tap is exactly that): the frame read of a keyboard that had just gone failed the
        // test with "No matches found".
        let keyboard: XCUIElementSnapshot
        do {
            keyboard = try keyboards.firstMatch.snapshot()
        } catch {
            // Gone between reads: hidden. `count` records any other query error (a timeout, a lost
            // connection) as `exists` used to, and a keyboard that is still there is not read as hidden.
            if keyboards.count == 0 { return false }
            XCTFail("Could not read the keyboard: \(error)")
            return false
        }
        return keyboard.frame.height > 1 && keyboard.frame.minY < frame.maxY - 1
    }

    /// Waits for the keyboard to be put away (gone, or zero-height at the foot on iPad).
    func waitForKeyboardToHide(timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while keyboardShowing && Date() < deadline { usleep(200_000) }
        return !keyboardShowing
    }

    /// Puts the software keyboard away so later controls are hittable.
    ///
    /// Never drag the form: New customer is interactively dismissible while Name is empty, so a
    /// downward pan can close the sheet (#460), and at accessibility sizes the focused name field
    /// fills the remaining viewport so the pan never reaches the scroll view. Done (MA-16) and
    /// Hide keyboard do not pull the sheet.
    @discardableResult
    func dismissSoftwareKeyboard(from _: XCUIElement? = nil, timeout: TimeInterval = 8) -> Bool {
        if waitForKeyboardToHide(timeout: 0.4) { return true }
        let deadline = Date().addingTimeInterval(timeout)
        while keyboardShowing && Date() < deadline {
            let hide = keyboards.buttons["Hide keyboard"]
            if hide.exists && hide.isHittable {
                hide.tap()
                if waitForKeyboardToHide(timeout: 1) { return true }
            }
            let done = buttons["keyboard-done"].firstMatch.exists
                ? buttons["keyboard-done"].firstMatch
                : buttons["Done"].firstMatch
            if done.waitForExistence(timeout: 1) {
                if done.isHittable {
                    done.tap()
                } else {
                    done.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                }
                if waitForKeyboardToHide(timeout: 1) { return true }
            }
        }
        return waitForKeyboardToHide(timeout: 1)
    }

    /// Shows the iPad sidebar when it is hidden (portrait, or folded in landscape).
    func showSidebar(file: StaticString = #filePath, line: UInt = #line) {
        // The shell first: docked beside the columns (landscape from 1100pt) the layout draws no
        // Show button, so a sidebar that is merely slow to become hittable (a sheet still leaving)
        // must be waited for, not taken for a hidden one.
        waitForShell(file: file, line: line)
        let show = buttons["sidebar-show"]
        if !show.exists {
            XCTAssertTrue(thorbisWaitToReach(buttons["sidebar-search"], timeout: 30), "The docked sidebar is not reachable", file: file, line: line)
            return
        }
        if buttons["sidebar-search"].waitForExistence(timeout: 2), buttons["sidebar-search"].isHittable { return }
        XCTAssertTrue(show.waitForExistence(timeout: 30), "No Show sidebar button", file: file, line: line)
        show.tap()
        XCTAssertTrue(buttons["sidebar-search"].waitForExistence(timeout: 5), "The sidebar did not show", file: file, line: line)
    }

    /// Opens a place (`jobs`, `inbox`, `priceBook`…) from the phone drawer or the iPad sidebar.
    func openPlace(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        guard usesTabletLayout else { return openFromDrawer(id, file: file, line: line) }
        // The shell first: the sidebar's own Search (docked beside the columns, or showing) or the
        // top bar's Show sidebar (hidden). Read before either is drawn, a docked sidebar looks
        // hidden, and `showSidebar` then waits for a Show button the docked layout never draws.
        waitForShell(file: file, line: line)
        let row = buttons["sidebar-\(id)"]
        if !thorbisCanReach(row) { showSidebar(file: file, line: line) }
        XCTAssertTrue(row.waitForExistence(timeout: 5), "No sidebar row \(id)", file: file, line: line)
        XCTAssertTrue(thorbisWaitToReach(row, timeout: 5), "Sidebar row \(id) is not reachable", file: file, line: line)
        let overlay = buttons["sidebar-show"].exists
        row.tap()
        if overlay {
            XCTAssertTrue(buttons["sidebar-search"].waitForNonExistence(timeout: 5),
                          "The sidebar did not close after picking \(id)", file: file, line: line)
        }
    }

    /// Opens search: the drawer's Search on the phone, the top bar's (or sidebar's) field on iPad.
    func openSearch(file: StaticString = #filePath, line: UInt = #line) {
        guard usesTabletLayout else { return openFromDrawer("search", file: file, line: line) }
        let field = buttons.matching(NSPredicate(format: "identifier IN %@", ["tablet-search", "sidebar-search"])).firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 30), "No search field in the iPad bar", file: file, line: line)
        field.tap()
    }

    /// Waits for the shell to be up: the drawer's menu circle on the phone, the sidebar or its
    /// Show button on iPad.
    @discardableResult
    func waitForShell(timeout: TimeInterval = 30, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        let ids = usesTabletLayout ? ["sidebar-show", "sidebar-search"] : ["drawer-menu"]
        let shell = buttons.matching(NSPredicate(format: "identifier IN %@", ids)).firstMatch
        let up = shell.waitForExistence(timeout: timeout)
        XCTAssertTrue(up, "The app's navigation did not appear", file: file, line: line)
        return up
    }

    /// Presses a hardware-keyboard shortcut and waits for `expected`, pressing once more if nothing
    /// answered. The retry covers XCUITest's simulated keyboard, not the app. XCTest attaches a
    /// virtual keyboard for each press and removes it about 0.2 s later. backboardd (BackBoard
    /// EventDelivery log) hands a ⌘ chord to the app as a command only once the app has registered
    /// its key commands ("new key command registrations for pid:N"); before that the letter lands
    /// without ⌘ (⌘K, ⇧⌘N), or SpringBoard takes the chord when its own table holds it (⌘F, ⌃⌘S).
    /// The app registers at launch or after the first keyboard comes (on the iPad 0.2-0.7 s later),
    /// and now and then only after a later one: then both presses miss (CI runs 45133610900,
    /// 45148171838 and 45573322329, BYR-1843; scripts/ci_cancelled_taps.py tells both forms apart
    /// in CI). The checks behind this (#139):
    /// - Stock Safari's first ⌘T routes the same way.
    /// - UIKit's own ⌘A (select all) in the search field fails on the first chord in 3 of 3 runs
    ///   ("Kitchen" + ⌘A + x gives "Kitchenx") and works on the second.
    /// - ⌘N failed its first press 3 of 3 times, like ⌘F, ⌘K, ⇧⌘N and ⌃⌘S.
    /// - The app's command never fired. Nothing app-side helped: a static Go menu without
    ///   `@FocusedValue`, waiting 8s, tapping first.
    /// - An unrelated chord first (⌘J) made the next shortcut work on its first press.
    @discardableResult
    func pressShortcut(_ key: String, _ modifiers: XCUIElement.KeyModifierFlags, expecting expected: XCUIElement,
                       timeout: TimeInterval = 4) -> Bool {
        typeKey(key, modifierFlags: modifiers)
        if expected.waitForExistence(timeout: timeout) { return true }
        typeKey(key, modifierFlags: modifiers)
        return expected.waitForExistence(timeout: timeout)
    }

    /// Finite, on-screen frame. Never asks XCTest for hittability: `isHittable` and `.tap()` throw
    /// on iOS 26 when the activation point is `{{inf, inf}, {0, 0}}` (rotation, XXXL, pinning tabs).
    func thorbisUsableFrame(of element: XCUIElement) -> CGRect? {
        guard element.exists else { return nil }
        let frame = element.frame
        guard frame.minX.isFinite, frame.minY.isFinite, frame.width.isFinite, frame.height.isFinite,
              frame.width > 1, frame.height > 1 else { return nil }
        let bounds = windows.firstMatch.exists ? windows.firstMatch.frame : self.frame
        let mid = CGPoint(x: frame.midX, y: frame.midY)
        guard bounds.contains(mid) else { return nil }
        return frame
    }

    /// `isHittable`, but false while the element is off screen or has no frame yet. Asked then, XCTest
    /// does not answer: it fails the test ("Failed to determine hittability … Activation point
    /// invalid"). 11 of the 53 iPhone UI jobs that failed from 13 Nov to 25 Dec 2026 ended that way.
    func thorbisCanReach(_ element: XCUIElement) -> Bool {
        thorbisUsableFrame(of: element) != nil && element.isHittable
    }

    /// Waits until `thorbisCanReach`. An `NSPredicate` on `hittable` asks XCTest the same question
    /// and fails the same way, so it must not be used for a control that can still be moving.
    func thorbisWaitToReach(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !thorbisCanReach(element) {
            guard Date() < deadline else { return false }
            usleep(200_000)
        }
        return true
    }

    /// The first match that is enabled, has its centre inside `bounds` and ends above `foot`, with
    /// its frame. One read counts the matches and one reads each (`snapshot()`), where asking a match
    /// for `exists`, `isEnabled` and `frame` in turn is a read apiece, and a read takes half a second
    /// on a busy Mac. Bound by index, for the reason `thorbisFrontButton` gives.
    func thorbisFirstEnabled(_ query: XCUIElementQuery, in bounds: CGRect,
                             above foot: CGFloat) -> (button: XCUIElement, frame: CGRect)? {
        for index in 0..<query.count {
            let button = query.element(boundBy: index)
            guard let seen = try? button.snapshot(), seen.isEnabled else { continue }
            let frame = seen.frame
            guard frame.midX.isFinite, frame.midY.isFinite, frame.width > 1, frame.height > 1, frame.maxY <= foot,
                  bounds.contains(CGPoint(x: frame.midX, y: frame.midY)) else { continue }
            return (button, frame)
        }
        return nil
    }

    /// The front-most matching button. A `ThorbisMenu` popover sits above the page, so `firstMatch`
    /// can be a row behind it with an invalid frame.
    func thorbisFrontButton(matching predicate: NSPredicate) -> XCUIElement {
        let query = buttons.matching(predicate)
        _ = query.firstMatch.waitForExistence(timeout: 5)
        // Bind by index: an element taken from `allElementsBoundByIndex` re-resolves by its label,
        // which is ambiguous when a page button behind the menu has the same name.
        let count = query.count
        for index in stride(from: count - 1, through: 0, by: -1) {
            let candidate = query.element(boundBy: index)
            if thorbisUsableFrame(of: candidate) != nil { return candidate }
        }
        return count > 0 ? query.element(boundBy: count - 1) : query.firstMatch
    }

    func thorbisFrameDump(_ element: XCUIElement, name: String) -> String {
        let frame = element.frame
        let bounds = windows.firstMatch.exists ? windows.firstMatch.frame : self.frame
        let usable = thorbisUsableFrame(of: element)
        return "\(name) label=\(element.label) id=\(element.identifier) frame=\(frame) window=\(bounds) app=\(self.frame) usable=\(usable as Any)"
    }

    /// Centre-taps `element` once its frame is usable. Falls back to an app-relative point only
    /// when the element still has no finite frame after a short wait.
    func thorbisTapCentre(_ element: XCUIElement, fallback: CGVector = CGVector(dx: 0.5, dy: 0.5)) {
        let deadline = Date().addingTimeInterval(3)
        while thorbisUsableFrame(of: element) == nil, Date() < deadline { usleep(200_000) }
        if thorbisUsableFrame(of: element) != nil {
            element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        } else {
            coordinate(withNormalizedOffset: fallback).tap()
        }
    }

    /// A swipe in from the screen's left edge at `y` (normalized), the phone drawer's and the iPad
    /// sidebar's gesture.
    func swipeInFromLeftEdge(atY y: CGFloat = 0.5) {
        let start = coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: y))
        start.press(forDuration: 0.05, thenDragTo: coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: y)))
    }

    /// Scrolls until `element` sits clear of the commit pinned at the screen's foot (the job page's
    /// Collect payment / Wrap up). A row under it still reports hittable, but a tap at its centre
    /// lands on the commit.
    func scrollClearOfFoot(_ element: XCUIElement, footHeight: CGFloat = 150) {
        let limit = windows.firstMatch.frame.height - footHeight
        for _ in 0..<6 where !element.isHittable || element.frame.maxY > limit { swipeUp(velocity: .slow) }
    }

    /// MA-16 Done above the keyboard (toolbar or the New customer sheet). The line's Close
    /// control also reads "Done" on screen; tests must not match that one.
    var keyboardDoneButton: XCUIElement { buttons["keyboard-done"] }

    /// The picker focuses its search after presentation. The text field can appear in an
    /// earlier snapshot while the sheet is still moving.
    func waitForPriceBookFocus(file: StaticString = #filePath, line: UInt = #line) {
        let circle = buttons["price-book-keyboard"].firstMatch
        XCTAssertTrue(circle.waitForExistence(timeout: 10), file: file, line: line)
        let focused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Hide keyboard"), object: circle)
        XCTAssertEqual(XCTWaiter.wait(for: [focused], timeout: 15), .completed,
                       "The search field takes focus when the picker opens", file: file, line: line)
    }

    /// Waits until price-book search exists, trying both element types.
    func waitForPriceBookSearch(timeout: TimeInterval = 10) -> XCUIElement {
        let field = textFields["price-book-search"]
        if field.waitForExistence(timeout: timeout) { return field }
        let search = searchFields["price-book-search"]
        _ = search.waitForExistence(timeout: 2)
        return search.exists ? search : field
    }

    func waitForLineDescription(timeout: TimeInterval = 10) -> XCUIElement {
        let field = textFields["line-description"]
        if field.waitForExistence(timeout: timeout) { return field }
        let view = textViews["line-description"]
        _ = view.waitForExistence(timeout: 2)
        return view.exists ? view : field
    }

    func waitForDescriptionLengthWarning(timeout: TimeInterval = 5) -> XCUIElement {
        let pred = NSPredicate(format: "label BEGINSWITH %@", "Error: Item descriptions can be up to 200 characters")
        let marked = otherElements.matching(identifier: "field-problem").matching(pred).firstMatch
        if marked.waitForExistence(timeout: timeout) { return marked }
        let texts = staticTexts.matching(pred).firstMatch
        _ = texts.waitForExistence(timeout: 2)
        return texts.exists ? texts : marked
    }

    /// Reveals an estimate/invoice "Add item" row and opens the price book. `.tap()` can miss when
    /// the pinned Save bar is still settling; the stable centre is the same path as Money tabs.
    func openPriceBook(from add: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(add.waitForExistence(timeout: 30), "Add item did not appear", file: file, line: line)
        let clear = frame.height * 0.7
        for _ in 0..<10 {
            guard add.exists else { break }
            if add.frame.maxY > 1 && add.frame.maxY <= clear { break }
            coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
                .press(forDuration: 0.05, thenDragTo: coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)))
        }
        add.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(buttons["price-book-done"].waitForExistence(timeout: 10), "Add item opens the price book", file: file, line: line)
    }
}

extension XCUIElement {
    /// XCTest's `waitForExistence(timeout:)`, without its first second when the element is already there.
    ///
    /// XCTest's own waits a second before it looks at all. In run 51846975658 that second was 48 of the
    /// 243 minutes the iPhone UI tests took (BYR-2018). This one looks first, and hands over to XCTest's
    /// when nothing is there yet. It has the same name on purpose: a test target's own member is chosen
    /// over an imported one, so every test uses it without being told to.
    ///
    /// - It returns while a page may still be sliding in. A tap waits for the app to be idle by itself;
    ///   a test that measures a frame waits for it with `thorbisWaitToReach` or `thorbisStableButton`.
    /// - Look once, and only at this element. `scripts/ci_cancelled_taps.py` knows a tap the simulator
    ///   lost by the steps "Tap", "Checking existence of X", "Waiting Ns for X to exist".
    func waitForExistence(timeout: TimeInterval) -> Bool {
        if exists { return true }
        // Through `AnyObject`, which only sees Objective-C methods: XCTest's, not this one again.
        return (self as AnyObject).waitForExistence?(timeout: timeout) ?? false
    }
}

extension XCTestCase {
    /// At a fractional origin XCTest can report a 44pt target as 43.99999999999994pt.
    /// Allow one unit of rounding in each screen coordinate, far below one device pixel.
    func assertMinimumTarget(_ frame: CGRect, points: CGFloat = 44,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertGreaterThanOrEqual(frame.width + frame.maxX.ulp, points, file: file, line: line)
        XCTAssertGreaterThanOrEqual(frame.height + frame.maxY.ulp, points, file: file, line: line)
    }

    /// Skips a test of a phone-only control, saying why it has no iPad counterpart.
    /// Callable from `setUpWithError`, which XCTest runs on the main thread.
    nonisolated func skipOnTablet(because reason: String) throws {
        let pad = MainActor.assumeIsolated { UIDevice.current.userInterfaceIdiom == .pad }
        if pad { throw XCTSkip("Phone layout only: \(reason)") }
    }
}
