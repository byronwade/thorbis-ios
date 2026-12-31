# Estimate handoff and list simplification

## Scope and source

BYR-1592 · Native iOS, local verification only. The branch starts at `278872c9`. The [design](../specs/2026-12-27-estimate-handoff-ux-design.md) and [plan](../plans/2026-12-27-estimate-handoff-ux.md) define the intended journey. Use the [design inventory](../../design/README.md) and [Thorbis Mobile on Paper](https://app.paper.design/file/01KY0S86CYXENWSH216F3ZB058/B-0) for the reference layouts.

R3 review scope covers choosing the wrong option, showing a different price at signing, retrying an uncertain save and leaving the customer window without staff authentication. The presentation uses existing operation IDs, permissions, issued terms and receipts. No API, database, pricing policy, session, provider, analytics or release flag changes.

## From technician to customer

1. Previously an empty estimate ended at an inactive action and repeated the same instruction. Save now identifies the missing item in place. Search, five filters, custom lines, copy, scanning, paste and options remain available. A search for Replace capacitor showed $125.00 and the $106.25 member price. Adding it restored Save draft and Save & present with the amount when the keyboard closed.
2. The builder names the destination before adding work. Even repeated names and names that already contain numbers must identify different options. Undo restores the original line and option. A percentage credit follows its own edited work and the current membership price. A saved credit stays unchanged when unrelated work changes.
3. The customer can compare options and see what is included. Review with no selection prompts a choice. Selecting Repair carried $480.00 into review, and Back retained the choice. In a separate $250.00 example, approval remained unavailable on the blank signature pad. No live estimate, signature, charge or message was submitted.
4. The customer can reopen another document on the same visit. Returning through the active document leaves staff controls locked. Hand-back returns to the staff screen through the existing authentication flow.

## Acceptance record

| Check | Evidence and limits |
| --- | --- |
| Journey and feature retention | The walkthrough above covers creation, selection, review, Back and exit. Single visits, jobs, customers and settings rows now sit directly on the canvas. Groups keep one panel. Saved views, search, filters, row actions and booking remain reachable. |
| Paper and shared components | Paper page B-0, design snapshot `2803f4aa`. Creation 35, comparison and approval 38 and 38A, documents 38B–D, Schedule 18 and 79, Jobs 20 and 20B, Customers 47 and Settings 65. Existing SwiftUI rows, tokens and adaptive customer controls carry the changes. The gallery records native phone layouts. |
| Identity and authority | Job handoff model and document tests cover authority changing mid-read, access revocation, the wrong receipt, missing membership and leaving a signing request. Selection uses option identity, independent of the text shown. Customer View verifies the active visit, multiple estimates, locked staff controls and hand-back. |
| Money and signatures | Tests cover discount and member price refresh, unchanged credits, failed verification, mismatched totals, the chosen price at the unsigned pad, stale terms, avoiding duplicate submission and reconciling an existing receipt. The long-price fixture retained $1,199,999,880.00. No live payment processor or customer consent was involved. |
| Offline and recovery | Empty validation, name-only edits, protected dismissal, undo after offering options, uncertain create, relinking a saved estimate and retry after a stale revision have regression coverage. A fresh API context must retire old selection authority. Live network interruption and on-device restoration after a reboot remain untested. |
| Accessibility and adaptation | Standard text, large accessibility sizes, narrow columns, light and dark screens, selection state, readable amounts, keyboard clearance and touch targets were checked with simulator layouts and accessibility queries. Contrast passed in four appearances. Simulated keyboard shortcuts passed. VoiceOver speech, physical keyboards, RTL and a physical Reduce Motion walkthrough remain unverified. |
| Reliability and performance | See the exact test runs below. Elapsed times describe test execution. They do not measure production latency, scrolling frame rate or startup. |
| Privacy and permissions | Read-only design previews use sample records. Permission loss and authenticated return are tested with fixtures. No new permission requests or logging paths. Remote customer media, camera denial and real biometric prompts remain unverified. |
| Release | The four highlights in `Thorbis/Resources/ReleaseNotes/2026-12-27-estimate-handoff.json` passed validation. Work remains local. No release archive, distribution signing, push or deployment. |
| TestFlight | No upload, processing or tester distribution. The existing release hold remains in force. |

## Reproducible checks

Xcode 26.3 on the Mac built `Thorbis` for testing. The runners used isolated iOS 26.3.1 QA simulators and their clones with `test-without-building`. The visible iPhone 17 Pro stayed on Today in Schedule with standard text, office tabs and read-only sample data during the final checks. The Windows and Mac copies initially matched across 597 normalized inputs at `364bc180`. The source check included Shared, Thorbis, both test directories, ThorbisWidgets and project.yml.

| Revision and run | Result |
| --- | --- |
| `364bc180` · iPhone 17 Pro | 2,276 unit and 109 selected UI tests passed. Zero failures. `PendingMediaStoreTests.testCommittedFilesUseProtectionUntilFirstUnlock` skipped because the simulator cannot expose the physical file-protection attribute. 916.448 seconds. |
| `364bc180` · iPad Pro 11-inch M4 | All 31 customer review and estimate creation or recovery tests passed. 439.547 seconds. |
| `b66ec37c` · iPhone 17 Pro | All 35 additional customer clarity, visit, recovery, signing, draft availability and hand-back tests passed in 288.099 seconds. Initially three visit checks matched the first navigation bar underneath the customer window. The revised tests require the visible document’s Back button and the visit home, retaining the staff lock assertions. Only tests changed. |

Independent source review approved `364bc180` after corrections for option naming, draft protection, pricing, search and narrow layouts. A separate review approved `b66ec37c`. The review covered the committed deltas and used the recorded simulator evidence.

Static checks include `python scripts/hidden_characters.py --check`, `python scripts/lint_stock_controls.py`, `python scripts/tests/contrast.py`, `python scripts/release_notes.py --check`, `python scripts/ui_test_shards.py --shards 4 --check`, `python scripts/ui_test_shards.py --tablet --shards 1 --check` and `git diff --check`. The shard checks validate discovery and scheduling for 492 phone tests in 46 classes and 129 tablet tests in 10 classes. The selected UI journeys cover part of the full scheme. Two tablet classes still use estimated scheduling weights pending three green CI samples.

## Keyboard and navigation checks

The editor previously joined a keyboard toolbar with a separate clearance inset. Xcode logged invalid frame dimensions while dismissing the keyboard, including in all four control runs. The shared Done action now stays above the keyboard. A draft note stays editable when Activity scrolls. Closing the keyboard leaves the text intact and does not post it. The estimate title keeps the search query and has only one Done while editing. Checklist navigation still uses its original keyboard controls.

- An independent review of `9b3159bc` found that the first change put Done on the scrolling composer. The regression test reproduced the movement. `06b858ed` puts the inset on the job screen, and tests check that the timeline moves while Done stays in place. All 9 checks in `activity-verify` passed in 159.505 seconds.
- The invoice tests at `7835ae3d` verify the amount on Save & issue. In the tax-change case the amount is $460.00 before saving. After reviewing the recalculated tax, the saved draft confirms $497.95. Quantity, edited unit price and accessibility cases check $3,035.00, $232.50 and $830.00. No invoice calculation or issue code changed.
- The first full entry run caught an early tap at y=328.67 while the job’s related links were loading. A wrap moved Activity to y=380.67. `7c54b055` uses the existing stable-button test helper before the first tap and verifies each section change. Both Photos tests passed three consecutive iterations in `photo-iterations`. The job header can still reflow as related records arrive.
- The first 87 customer checks passed with runtime warnings in three document tests. Each used the debug-only Sample connection control. `b1d2c534` uses the shared popover inside Customer View for the same actions. The three cases passed in 104.233 seconds on iPhone with no runtime warnings. They also passed on iPad. The production customer window, privacy shield and staff authentication were unchanged.
- A previous combined iPhone run was interrupted during invoice editing. It had 2,441 passes, two unsuccessful cases and one skip. It is excluded from the totals below. The revised checks wait for the price book to focus before entering the query. Separate invoice, entry and customer runs supersede that attempt.

Independent read-only reviews approved the corrected keyboard and Activity diff through `06b858ed`, the invoice tests at `7835ae3d`, the job navigation tests at `7c54b055` and the debug menu at `b1d2c534`. The local checkout matched the Mac on all 597 normalized files at `b1d2c534`. SHA-256 of the sorted path and content manifest was `69508f4d89b1fb48602779d5f0ed4504047e24a00897f3311674db6b359f34b3`.

## Comparing the same checks

For the 109 iPhone UI cases common to `final-iphone` and the latest passing result per identifier below, 11 tests had invalid frame warnings and two had grouped runtime warnings in the earlier result. None had runtime warnings in the later result. Median end-to-end test duration went from 13.332 to 14.176 seconds. For 31 shared iPad cases, warnings went from five tests to zero. The median went from 14.734 to 16.052 seconds. The runs include XCTest launch, waiting, new assertions and input on a shared Mac. These timings do not isolate app performance.

## Verification by test group

| Export | Revision | Scope | Result | Seconds |
| --- | --- | --- | --- | ---: |
| `invoice-check` | `7835ae3d` | iPhone invoice catalog and payments | 31 passed | 422.041 |
| `proof-entry-final` | `7c54b055` | iPhone unit tests, estimate creation, search, handoff, job and navigation checks | 2,276 unit and 75 UI passed, one hardware-only skip | 677.152 |
| `proof-customer-final` | `b1d2c534` | iPhone customer documents, financial rows, price book and refused swipe | 92 passed | 781.745 |
| `proof-tablet` | `b1d2c534` | iPad Pro 11-inch M4 estimate creation and review, Activity, document recovery and hand-back | 36 passed | 425.593 |
| `proof-handoff` | `b1d2c534` | Additional approval, estimate browser and role navigation scenarios | 48 passed, 15 failed before the test changes below | 1,426.020 |
| `handoff-visible-back` | `d8a05f32` | iPhone rerun of the 15 affected scenarios | 15 passed | 472.777 |
| `handoff-navigation-complete` | `d8a05f32` | All 68 handoff cases and 11 tab cases on iPhone | 78 passed, one canceled touch | 1,681.756 |
| `handoff-canceled-tap` | `d8a05f32` | The single affected case with identical code and assertions | 1 passed | 52.495 |
| `additional-navigation` | `d8a05f32` | iPhone Jobs, Settings, drawer, keyboard, invoice return and swipe actions | 39 passed | 465.111 |
| `tablet-shortcuts` | `d8a05f32` | iPad sidebar, Jobs, shortcuts, price book and swipe actions | 28 passed, 3 failed before the iPad changes | 592.153 |
| `tablet-settings-schedule` | `4d5e4fcb` | iPad Settings, sidebar visibility, edge swipe and scheduling | 5 passed | 92.902 |
| `phone-settings-schedule` | `4d5e4fcb` | iPhone Settings, closed drawer and scheduling | 3 passed | 51.365 |

## Customer handoff and phone navigation

Xcode finished the interrupted session’s 63 extra cases on the Mac. The .xcresult and saved logs showed 12 failures following an unscoped Back tap. The staff job can report a Back button beneath the protected customer window. The tests now target the active estimate number or the Estimates navigation bar. They still check that the previous selection survives, a rejected price stays unavailable and going back mid-approval stops further submissions.

The paging test now waits for Load more to clear the fixed Review button completely. It keeps the check that opening the next page reuses the first verified revision. The technician and owner tab tests verify the existing 12-point margins, 48-point outer buttons, 44-point minimum tap width and equal slots across the available space. These adjustments at `d8a05f32` affect only UI tests. At this revision the Mac and Windows manifests matched on all 597 inputs with SHA-256 `09b37d67367ee5c845d4f0037e3aa4730db44d63769816b779f7c2908881d544`.

An independent read-only review approved `d8a05f32`. One test, `testAnswerLandingDuringTheBackSlideSendsNothingMore`, stopped at the first selection in the combined run. XCTest requested a tap at (201, 244) at 05:11:24.822 EST on December 28. The simulator logged `unknown digitizer` at 05:11:24.833. The next step waited for that selection. The project’s `scripts/ci_cancelled_taps.py` function `lost_tap` matched the test steps to this canceled input. The selected case had not reached signing or sent an approval.

The original result is preserved. The serial rerun used the same binary. The script’s `confirm` command verified that exactly this case passed with no errors. The test observed one signature registration, one approval request and a stopped run before the held reply arrived. No later registration or approval followed Back. See `handoff-navigation-complete-selection.log`, `handoff-navigation-complete-input.log` and the two exports above.

## Coverage and limits

The iPad Settings action had its spoken label but lacked the identifier used to find it. It now exposes `sidebar-settings` alongside the same label and action. The iPad scheduling test had tapped All jobs immediately after navigating from the sidebar. The failure captured My jobs still selected. The test now waits for the existing All jobs control to settle and requires selection before opening the same unassigned visit. The exact job title and Save schedule checks remain in place. Settings opened in both orientations. The hidden sidebar left the accessibility tree and an edge swipe brought it back.

Independent review approved `4d5e4fcb` and confirmed that the Settings button retains its VoiceOver label and button trait. The final source and tests matched on all 597 inputs on both machines at `4d5e4fcb`. The normalized manifest SHA-256 was `f83e74e05dc2c6404950ee07f4997b408ae3174d182013c59efb366480fd1350`. The visible phone retained the preview built at `b1d2c534`. The only subsequent change to the app itself was the iPad sidebar identifier.

Each identifier counts once per device, using its latest result. Across these runs 2,276 iPhone unit tests, 300 iPhone UI tests and 69 iPad UI tests passed. The final results include all 68 handoff and 11 tab tests on iPhone. No final result failed or contained a runtime warning. One unit case requires physical file protection and was skipped. The local `verification-4d5e4fcb.json` records the test names, export order, file hashes, overlaps and latest outcomes. Earlier failed runs remain in the evidence folder. All 30 result export hashes in the local record were checked against the saved files.

These are focused simulator checks. The following classes were outside this run or only partly covered. Platform-specific cases count in the source inventory even when they only apply to the other layout.

- iPhone classes outside the run were `SetupRecoveryUITests`, `CommsInboxScreenshotUITests`, `CommsInboxUITests`, `CommsTextHandoffUITests`, `CustomerPhotoRollupUITests`, `InboxVisualUITests`, `InvoiceRevisionsUITests`, `JobCustomerLocationsUITests`, `JobDocumentsUITests`, `JobDocumentsSafetyUITests`, `JobMediaQueueUITests`, `JobOnsiteCustomerShortcutUITests`, `LongLocationMenuUITests`, `OnPhonePlacesUITests`, `PriceBookStandaloneUITests`, `PublicEstimateMoneyUITests`, `SavedWorkReviewUITests` and `TodayStopCardsUITests`.
- Partial iPhone coverage was `CustomerDocumentBookMoneyUITests` 3/15, `DrawerGearMenuUITests` 11/13, `KeyboardShortcutUITests` 3/4 and `OnSiteHelpersUITests` 1/4.
- The iPad run omitted `PriceBookStandaloneUITests` and `SavedWorkReviewUITests` from the scheduled inventory. Partial coverage was `DrawerGearMenuUITests` 6/13, `JobOverviewUITests` 1/23 and `RowSwipeUITests` 4/5. The iPad also ran cases from `CustomerDocumentBookRecoveryUITests` and `CustomerDocumentBookUITests` beyond its usual scheduled classes.

## Local evidence and recovery

The workstation evidence folder `thorbis-ios-handoff-41e8ea78` under `Documents/Codex/2026-12-27` contains `index.html` and the original phone captures. The offline copy `Thorbis-iPhone.html` contains the same 18 PNGs, verified byte for byte. The gallery uses 18 complete 402 × 874 point screens at standard iPhone text size. Schedule, Jobs and Customers use the phone’s default bottom navigation. The debug fixture otherwise forces the sidebar. No saved navigation or accessibility preference was changed. `phone-tabs-ready` and `phone-tabs-tech` compare office and technician views of the same day. `phone-new`, `phone-search`, `phone-populated`, `phone-packages`, `phone-selected`, `phone-review`, `phone-sign-review` and `phone-signature` show the core handoff. `customer-before.png` and `entry-search.png` are earlier comparisons. The accessibility stress captures are excluded from the gallery. Earlier stress runs explicitly requested accessibility text sizes. The raw device image is 1,206 × 2,622 pixels at 3× display scale. Each gallery image shows all 402 × 874 points at 1×.

For a standard office preview, use the debug launch arguments `--paper-preview --paper-preview-screen schedule --paper-preview-role office --paper-preview-nav bottom -UIPreferredContentSizeCategoryName UICTContentSizeCategoryL`. Replace `office` with `tech` for the technician view. These launch arguments only affect this run. Verify the entire phone screen, including the bottom bar. Keep accessibility stress checks separate from the product gallery.

Use the export names above or the earlier `final-iphone`, `final-ipad` and `final-visit` with suffixes `-summary.json` and `-by-case.txt` for exported Xcode counts and test names. Console lines can be interleaved across test workers. The structured results include every test.

To roll back, review and revert the owned changes on this branch in reverse order, preserving unrelated local work. The starting revision is `278872c921050a82c1b003b20b18a07ddf3ed8f2`. No data migration is required.
