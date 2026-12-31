# Estimate Handoff UX Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Remove estimate-builder and customer-option dead ends while making the handoff readable at default and accessibility text sizes.

**Architecture:** Keep `NewEstimateView`, `EstimateBuilderSection`, `CustomerEstimateFlow`, and `CustomerEstimatePresentation` as the owners. Change only presentation, validation dispatch, and option-focus behavior; preserve the existing create/save/issued-revision/approval pipelines and canonical server authority.

**Tech Stack:** SwiftUI, XCTest, existing Thorbis Paper components and tokens, Python release/contrast/stock-control checks, Xcode 26.3 iOS Simulator.

## Global Constraints

- Follow `AGENTS.md`, `docs/design/ios-golden-rules.md`, and `docs/design/ios-implementation-process.md`.
- No API fields, business rules, money calculation changes, permission changes, or approval/signature contract changes.
- Use Inter 400/500, semantic `Theme` tokens, one ink commit, 44pt staff targets, and 56pt customer targets.
- Do not preselect an option or treat selection as approval.
- Preserve all five price-book filters, copy-past-estimate, scan/paste, option authoring, totals, discounts, and recovery states.
- Run UI actions only through the `agent-device.cmd` binding returned by `device_open`; SSH is for source sync/build/test only.
- Add one What's new JSON note and record actual evidence and unrun qualification in `docs/superpowers/execution/2026-12-27-estimate-handoff-ux.md`.
- Execute inline with `executing-plans`; do not dispatch subagents.

---

### Task 1: Actionable empty estimate and large-text builder reflow

**Files:**
- Modify: `Thorbis/Sources/NewEstimateView.swift`
- Modify: `Thorbis/Sources/EstimateBuilder.swift`
- Test: `ThorbisTests/NewEstimateCreationTests.swift`

**Interfaces:**
- Consumes: existing `NewEstimateView.showProblems()`, `EstimateBuilderSection.addItemNote`, `FlowRow`, and `PaperPageTitle`.
- Produces: internal `NewEstimateView.showProblems() -> Bool`, internal `NewEstimateView.lineItemsProblem: String?`, and internal `NewEstimateView.subtitle: String?` for regression tests; no public API.

- [ ] **Step 1: Write the failing tests**

Append to `NewEstimateCreationTests`:

```swift
func testEmptyEstimateCommitRunsInlineValidation() {
    let view = NewEstimateView(customerID: "customer-1", title: "Repair")

    XCTAssertFalse(view.showProblems())
    XCTAssertEqual(view.lineItemsProblem, "Add at least one item.")
}

func testSubtitleSeparatesIdentityFromDraftTime() throws {
    let view = NewEstimateView(customerID: "customer-1", jobID: "job-002214", title: "Repair")
    let subtitle = try XCTUnwrap(view.subtitle)
    let lines = subtitle.components(separatedBy: "\n")

    XCTAssertEqual(lines.count, 2)
    XCTAssertTrue(lines[0].hasPrefix("JOB-002214"))
    XCTAssertFalse(lines[0].contains("Draft"))
    XCTAssertTrue(lines[1].hasPrefix("Draft · Today,"))
}
```

- [ ] **Step 2: Run the tests and verify RED**

Sync the current checkout to the Mac, normalize JSON line endings, regenerate the project, and run only this class:

```bash
ssh byronwade@192.168.50.221 'cd /Users/byronwade/thorbis-projects/thorbis-ios && PATH=/opt/homebrew/bin:/usr/local/bin:$PATH xcodegen generate && xcodebuild -project Thorbis.xcodeproj -scheme Thorbis -sdk iphonesimulator -destination "platform=iOS Simulator,id=978BD131-9C9F-401A-B6EA-0CBB6CBD1AF7" -derivedDataPath /tmp/thorbis-estimate-dd test -only-testing:ThorbisTests/NewEstimateCreationTests'
```

Expected: compilation fails because `showProblems()`, `lineItemsProblem`, and `subtitle` are private or absent. Do not implement until this failure is observed.

- [ ] **Step 3: Expose the existing validation for the regression test**

In `NewEstimateView`, change `private func showProblems()` to `func showProblems()` and add this read-only accessor beside it:

```swift
var lineItemsProblem: String? { linesProblem }
```

Leave every statement in the existing function unchanged. Its empty-line branch must continue to return `false` and assign `"Add at least one item."` to `linesProblem`.

- [ ] **Step 4: Separate header metadata without dropping facts**

Replace `subtitle` with this internal computed property:

```swift
var subtitle: String? {
    let identity = [
        jobID.map { "JOB-\(RecordReference.tail($0))" },
        customerID.isEmpty ? nil : store.customerName(customerID)
    ].compactMap { $0 }.joined(separator: " · ")
    let draft = created == nil ? "Draft · Today, \(opened.tradeTime)" : ""
    let lines = [identity, draft].filter { !$0.isEmpty }
    return lines.isEmpty ? nil : lines.joined(separator: "\n")
}
```

Replace the name label's `HStack` with a vertical stack:

```swift
VStack(alignment: .leading, spacing: 2) {
    Text("Name").font(Theme.font(13, weight: .medium)).foregroundStyle(Theme.muted)
    Text("Your customer sees this").font(Theme.font(13)).foregroundStyle(Theme.subtleForeground)
}
.padding(.horizontal, 4).accessibilityHidden(true)
```

- [ ] **Step 5: Make the empty commit run validation**

In `commitBar`, keep `isEmptyDraft`, but make `presentPrimary` false while empty and make the empty primary title `Save estimate`:

```swift
let presentPrimary = !recovering && !isEmptyDraft && canPresentAfterSave
```

In `primaryLabel`, replace:

```swift
if isEmptyDraft { return "Add an item to save" }
```

with:

```swift
if isEmptyDraft { return "Save estimate" }
```

Delete the entire `else if isEmptyDraft` branch containing the inert `Button { }` and its duplicate helper text. The existing final `else` then renders one enabled Save estimate commit when `canCommit` is true; its action remains `commit(present: presentPrimary)`, which calls `showProblems()` before `save()`.

- [ ] **Step 6: Wrap filters and simplify Add item at accessibility sizes**

Add to `NewEstimateView`:

```swift
@Environment(\.dynamicTypeSize) private var typeSize
```

Extract the existing filter `ForEach` into this private view:

```swift
@ViewBuilder private var kindFilterButtons: some View {
    ForEach(PriceBookKindFilter.allCases, id: \.self) { filter in
        Button { searchKind = filter } label: {
            Text(filter.title).choiceChip(isOn: searchKind == filter)
        }
        .buttonStyle(PressStyle())
        .accessibilityIdentifier("estimate-kind-\(filter.rawValue)")
    }
}
```

Replace the horizontal filter `ScrollView` with:

```swift
if typeSize.isAccessibilitySize {
    FlowRow(spacing: 8, lineSpacing: 8) { kindFilterButtons }
} else {
    ScrollView(.horizontal, showsIndicators: true) {
        HStack(spacing: 8) { kindFilterButtons }
    }
}
```

In `EstimateBuilderSection.body`, move the existing label/count/menu `HStack` and optional `caption` out of `if !lines.isEmpty` so `Line items` and `0 items` are visible for an empty draft. Keep the `PaperCard` inside `if !lines.isEmpty`.

In `addItemField`, hide only the visual trailing note at accessibility sizes and retain it in VoiceOver:

```swift
if let addItemNote, !dynamicTypeSize.isAccessibilitySize {
    Text(addItemNote).font(Theme.font(13)).foregroundStyle(Theme.muted).lineLimit(1)
}
```

Replace its accessibility value with:

```swift
.accessibilityValue([label, addItemNote].compactMap { $0 }.joined(separator: " · "))
```

- [ ] **Step 7: Remove secondary-action card chrome**

In `copyPastRow`, remove the `.background(Theme.panel, in: RoundedRectangle(...))` and `.overlay(RoundedRectangle(...).strokeBorder(...))` modifiers. Change its horizontal padding to `4`, retain `frame(minHeight: 48)`, and keep the existing icon, title, chevron, action, hint, and identifier.

In `offerOptionsRow`, remove `.background(Theme.card, in: RoundedRectangle(...))`. Change its horizontal padding to `4`, retain `frame(minHeight: 56)`, and keep both text lines, the chevron, action, and identifier. Keep `.contentShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))` so the whole quiet row remains tappable.

- [ ] **Step 8: Run focused tests and static checks**

Run the Step 2 command again, then:

```bash
python3 scripts/lint_stock_controls.py
python3 scripts/tests/contrast.py
python3 scripts/hidden_characters.py --check
```

Expected: `NewEstimateCreationTests` passes; stock-control lint and hidden-character checks pass; contrast reports `FAILURES: 0`.

- [ ] **Step 9: Commit Task 1**

```bash
git add Thorbis/Sources/NewEstimateView.swift Thorbis/Sources/EstimateBuilder.swift ThorbisTests/NewEstimateCreationTests.swift
git commit -m "fix(estimate): Guide empty saves and reflow builder controls"
```

---

### Task 2: Guided customer option selection and one VoiceOver choice

**Files:**
- Modify: `Thorbis/Sources/CustomerPresentation.swift`
- Test: `ThorbisTests/CustomerPresentationTests.swift`

**Interfaces:**
- Consumes: `CustomerEstimateFlow.review()` and the existing option cards/bottom bar.
- Produces: `@discardableResult CustomerEstimateFlow.review() -> Bool`; it returns whether review opened and never selects an option itself.

- [ ] **Step 1: Write the failing test**

Add to `CustomerPresentationTests`:

```swift
func testReviewAttemptWithoutAnOptionReportsFailureWithoutSelectingOne() {
    var flow = CustomerEstimateFlow(estimate: estimate(options: options))

    XCTAssertFalse(flow.review())
    XCTAssertEqual(flow.step, .choose)
    XCTAssertNil(flow.selectedOptionID)
    XCTAssertNil(flow.total)

    flow.choose("good")
    XCTAssertTrue(flow.review())
    XCTAssertEqual(flow.step, .review)
    XCTAssertEqual(flow.selectedOptionID, "good")
}
```

- [ ] **Step 2: Run the test and verify RED**

```bash
ssh byronwade@192.168.50.221 'cd /Users/byronwade/thorbis-projects/thorbis-ios && xcodebuild -project Thorbis.xcodeproj -scheme Thorbis -sdk iphonesimulator -destination "platform=iOS Simulator,id=978BD131-9C9F-401A-B6EA-0CBB6CBD1AF7" -derivedDataPath /tmp/thorbis-estimate-dd test -only-testing:ThorbisTests/CustomerPresentationTests'
```

Expected: compilation fails because `XCTAssertFalse(flow.review())` receives `Void` instead of `Bool`.

- [ ] **Step 3: Return the review outcome without changing flow authority**

Replace the flow method with:

```swift
@discardableResult
mutating func review() -> Bool {
    guard canReview else { return false }
    step = .review
    return true
}
```

Existing callers may continue ignoring the result. Do not change `canReview`, `choose`, `useIssuedRevision`, totals, or initial step selection.

- [ ] **Step 4: Add option guidance and accessibility focus**

Add to `CustomerEstimatePresentation`:

```swift
@State private var selectionProblem: String?
@AccessibilityFocusState private var focusedOptionID: String?
```

Extend the selected-option change handler:

```swift
.onChange(of: flow.selectedOptionID) { _, _ in
    strokes = []
    selectionProblem = nil
}
```

On the option's top title/total button, replace the custom accessibility label/value/traits block with:

```swift
.accessibilityHidden(true)
```

On the visible bottom `Choose this option` / `Selected` button, remove `.accessibilityHidden(true)` and add:

```swift
.accessibilityElement(children: .ignore)
.accessibilityLabel(selected ? "\(option.title), selected" : "Choose \(option.title)")
.accessibilityValue("Total \(total)")
.accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
.accessibilityFocused($focusedOptionID, equals: option.id)
.accessibilityIdentifier("customer-option-choice-\(option.id)")
```

This preserves both touch targets while exposing one VoiceOver choice and one separate `See what's included` action per option.

- [ ] **Step 5: Make the unselected commit useful**

In the `.choose` bottom-bar case, replace the disabled-when-unselected commit and unconditional hint with:

```swift
CustomerPresentationCommit(title: flow.reviewTitle, enabled: true, busy: false, type: type) {
    if flow.review() {
        selectionProblem = nil
    } else {
        selectionProblem = "Choose one option to review it."
        focusedOptionID = flow.options.first?.id
    }
}
.accessibilityIdentifier("customer-review-choice")
if let selectionProblem {
    hint(selectionProblem)
} else if let error {
    hint(error, danger: true)
}
```

Keep the existing `Not today` and `Job documents` actions immediately after this block.

- [ ] **Step 6: Run focused tests and static checks**

Run the Step 2 command again, then:

```bash
python3 scripts/lint_stock_controls.py
python3 scripts/tests/contrast.py
python3 scripts/hidden_characters.py --check
```

Expected: all `CustomerPresentationTests` pass; all three checks pass with `FAILURES: 0` from contrast.

- [ ] **Step 7: Commit Task 2**

```bash
git add Thorbis/Sources/CustomerPresentation.swift ThorbisTests/CustomerPresentationTests.swift
git commit -m "fix(customer): Guide option selection and deduplicate VoiceOver"
```

---

### Task 3: Minimal singleton grouping across Jobs, Schedule, Customers, and Settings

**Files:**
- Modify: `Thorbis/Sources/DesignSystem/PaperPrimitives.swift`
- Modify: `Thorbis/Sources/PaperWorkViews.swift`
- Modify: `Thorbis/Sources/PaperCustomerViews.swift`
- Modify: `Thorbis/Sources/AccountPaperKit.swift`
- Modify: `Thorbis/Sources/SettingsView.swift`
- Test: `ThorbisTests/AppWidePolishTests.swift`

**Interfaces:**
- Consumes: existing `PaperRowsCard`, `paperRowsCardSlice`, `AccountGroup`, and section arrays.
- Produces: `PaperGroupFraming.framed(rowCount: Int) -> Bool`, an opt-in `framed` parameter on both row-container APIs and `AccountGroup`; all existing callers default to framed.

- [ ] **Step 1: Write the failing grouping test**

Add to `AppWidePolishTests`:

```swift
func testOnlyMultiRowGroupsUsePanels() {
    XCTAssertFalse(PaperGroupFraming.framed(rowCount: 0))
    XCTAssertFalse(PaperGroupFraming.framed(rowCount: 1))
    XCTAssertTrue(PaperGroupFraming.framed(rowCount: 2))
    XCTAssertTrue(PaperGroupFraming.framed(rowCount: 20))
}
```

- [ ] **Step 2: Run the test and verify RED**

```bash
ssh byronwade@192.168.50.221 'cd /Users/byronwade/thorbis-projects/thorbis-ios && xcodebuild -project Thorbis.xcodeproj -scheme Thorbis -sdk iphonesimulator -destination "platform=iOS Simulator,id=978BD131-9C9F-401A-B6EA-0CBB6CBD1AF7" -derivedDataPath /tmp/thorbis-estimate-dd test -only-testing:ThorbisTests/AppWidePolishTests'
```

Expected: compilation fails because `PaperGroupFraming` does not exist.

- [ ] **Step 3: Add the shared grouping rule and opt-in container parameters**

Add to `PaperPrimitives.swift`:

```swift
enum PaperGroupFraming {
    static func framed(rowCount: Int) -> Bool { rowCount > 1 }
}
```

In `PaperRowsCard`, put `var framed = true` before `@ViewBuilder var content` and replace its background with:

```swift
.background(framed ? Theme.panel : Color.clear, in: shape)
```

Change the slice modifier signature to `paperRowsCardSlice(first: Bool, last: Bool, framed: Bool = true)` and use the same conditional background. Retain its clipping and all other modifiers so swipe geometry stays stable.

In `AccountGroup`, add `var framed = true` before `@ViewBuilder var content` and replace its background with the same conditional expression. Keep the section label, clip shape, row content, and layout unchanged.

- [ ] **Step 4: Unframe singleton Schedule and Jobs groups**

At both Schedule group call sites (`section` and `doneToday`), use:

```swift
PaperRowsCard(framed: PaperGroupFraming.framed(rowCount: list.count)) { jobRows(list, leading: leading, week: week) }
```

For `doneToday`, use `PaperRowsCard(framed: PaperGroupFraming.framed(rowCount: done.count)) { jobRows(done, leading: .time) }`. At the Jobs lazy-list slice, append `framed: PaperGroupFraming.framed(rowCount: jobs.count)` to `paperRowsCardSlice`.

Do not change grouping, filtering, ordering, swipe actions, row content, or navigation.

- [ ] **Step 5: Unframe singleton Customer letter groups**

At the Customers lazy-list slice, use:

```swift
.paperRowsCardSlice(
    first: rowIndex == 0,
    last: rowIndex == section.1.count - 1,
    framed: PaperGroupFraming.framed(rowCount: section.1.count)
)
```

Keep alphabetical/recent grouping and Archive swipe behavior unchanged.

- [ ] **Step 6: Quiet the singleton Settings groups**

Replace the opening line `AccountGroup(title: "Account") {` with `AccountGroup(title: "Account", framed: false) {`. Replace `AccountGroup(title: "Notifications") {` with `AccountGroup(title: "Notifications", framed: false) {`.

Retain every existing child statement verbatim. Keep Appearance, Work preferences, App, and all other `AccountGroup` consumers framed by default.

- [ ] **Step 7: Run focused tests and static checks**

Run the Step 2 command again, then:

```bash
python3 scripts/lint_stock_controls.py
python3 scripts/tests/contrast.py
python3 scripts/hidden_characters.py --check
```

Expected: `AppWidePolishTests` passes and all static checks report success with `FAILURES: 0` from contrast.

- [ ] **Step 8: Commit Task 3**

```bash
git add Thorbis/Sources/DesignSystem/PaperPrimitives.swift Thorbis/Sources/PaperWorkViews.swift Thorbis/Sources/PaperCustomerViews.swift Thorbis/Sources/AccountPaperKit.swift Thorbis/Sources/SettingsView.swift ThorbisTests/AppWidePolishTests.swift
git commit -m "style(lists): Unframe singleton groups and quiet settings"
```

---

### Task 4: Release note, full verification, and execution evidence

**Files:**
- Create: `Thorbis/Resources/ReleaseNotes/2026-12-27-estimate-handoff-clarity.json`
- Create: `docs/superpowers/execution/2026-12-27-estimate-handoff-ux.md`

**Interfaces:**
- Consumes: Tasks 1–3 and the existing release-note/check tooling.
- Produces: user-facing update copy and an exact evidence record; no runtime interface.

- [ ] **Step 1: Add the What's new note**

```json
{
  "id": "2026-12-27-estimate-handoff-clarity",
  "date": "2026-12-27",
  "highlights": [
    {
      "symbol": "doc.text.magnifyingglass",
      "title": "Clearer estimate handoff",
      "detail": "Add work with fewer boxes and repeated prompts, then guide customers to choose and review an option."
    }
  ],
  "fixes": 8
}
```

- [ ] **Step 2: Run the complete local checks and full unit suite**

```bash
python3 scripts/lint_stock_controls.py
python3 scripts/tests/contrast.py
python3 scripts/release_notes.py --check
python3 scripts/hidden_characters.py --check
ssh byronwade@192.168.50.221 'cd /Users/byronwade/thorbis-projects/thorbis-ios && xcodebuild -project Thorbis.xcodeproj -scheme Thorbis -sdk iphonesimulator -destination "platform=iOS Simulator,id=978BD131-9C9F-401A-B6EA-0CBB6CBD1AF7" -derivedDataPath /tmp/thorbis-estimate-dd build-for-testing && xcodebuild -project Thorbis.xcodeproj -scheme Thorbis -sdk iphonesimulator -destination "platform=iOS Simulator,id=978BD131-9C9F-401A-B6EA-0CBB6CBD1AF7" -derivedDataPath /tmp/thorbis-estimate-dd test-without-building -only-testing:ThorbisTests'
```

Expected: all local checks pass, build succeeds, and the full `ThorbisTests` run reports zero failures. Record exact counts.

- [ ] **Step 3: Install and exercise the real preview flows**

Install the built app through the bound device command. Use `agent-device.cmd open com.thorbis.field --relaunch --launch-args=--paper-preview --launch-args=--paper-preview-screen --launch-args=<screen>` for `new-estimate`, `present-estimate`, `present-estimate-review`, `present-estimate-detail`, `jobs`, `schedule-week`, `customers`, and `settings`.

Verify these outcomes with screenshots and interactive snapshots:

- Empty `Save estimate` shows `Add at least one item.` beside Line items and performs no create request.
- Default text retains horizontal filters; Accessibility Large wraps all five without truncating Add item.
- One accessible option-choice element exists per customer option, plus one included-details action.
- `Choose an option` focuses the first option and shows guidance without selecting it or advancing.
- Selecting an option exposes `Selected`, then review shows its exact total and Back to options works.
- Jobs, Schedule, Customers, and Settings show singleton rows directly on the canvas, retain panels for multi-row groups, and preserve every previous action.
- Light and dark captures remain within the existing token/contrast system.

Restore large text size and light appearance after the checks, leaving the app on `schedule`.

- [ ] **Step 4: Write the execution record with actual results**

Create `docs/superpowers/execution/2026-12-27-estimate-handoff-ux.md` with the design/plan links, commits, exact test counts and check outputs, before/after observations, screenshot paths, accessibility results, and explicit not-tested entries for physical devices, provider payments, remote customer media, and any XCUITest classes not run. Include the process evidence table required by `docs/design/ios-implementation-process.md`; do not claim whole-app or release qualification.

- [ ] **Step 5: Review the final diff and commit**

```bash
git diff --check
git status --short
git add Thorbis/Resources/ReleaseNotes/2026-12-27-estimate-handoff-clarity.json docs/superpowers/execution/2026-12-27-estimate-handoff-ux.md
git commit -m "docs(estimate): Record handoff UX verification and release note"
git status --short
```

Expected: the final status is clean. Do not push or open a PR unless separately requested.
