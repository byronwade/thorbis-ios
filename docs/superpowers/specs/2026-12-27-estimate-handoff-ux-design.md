# Minimal estimate handoff and app-wide decluttering

Status: user selected the estimate handoff as the next UX priority on 27 December 2026, then directed that everything become more minimal without cluttering screens or losing features. This is a native presentation and interaction program with an estimate-first slice, not a shipped contract. Implementation proceeds under the repository's recorded continuous-implementation direction; canonical estimate, approval, payment, tenant, and revision behavior remains authoritative.

## Outcome

A technician can name an estimate, add priced work, choose whether to offer options, and save or present it without deciphering duplicate controls or fighting clipped text. The customer can compare options, inspect exactly what is included, review the selected amount, and continue to signing with a clear selected state at default and accessibility text sizes.

Across the app, the same hierarchy removes unnecessary containers and repeated chrome while preserving every destination and action: actual records and multi-row groups stay on paper; singleton groups and secondary actions sit directly on the canvas. Frequent work stays direct and advanced features keep their existing labelled disclosures.

This program improves the existing handoff and shared patterns. It does not rebuild the estimate workspace, add API fields, alter money calculations, or widen approval and payment capabilities.

## Evidence and current friction

Live iPhone 17 Pro captures of `new-estimate` at default text and Accessibility Large showed:

- The job number, customer, draft state, and timestamp form one dominant wrapping subtitle before the task begins.
- The name label and its explanation read as one continuous line.
- Horizontally scrolling kind chips clip at the screen edge without making the additional choices clear.
- The Add item row's trailing explanation truncates at Accessibility Large.
- Empty-state guidance appears both below Add item and below a disabled commit.
- The disabled empty-state commit cannot explain the missing requirement through the existing validation path.

The existing Paper PYO source, `NewEstimateView`, `CustomerPresentation`, and the estimate-workspace design remain the layout and behavior authorities. This is routine refinement of those patterns; no new Mobbin research is required.

## Approaches considered

1. **Focused handoff refinement — selected.** Reuse the current builder, shared fields/chips/commits, and customer flow. Fix hierarchy, reflow, empty-state validation, and selection clarity with regression tests and device captures. This addresses observed friction with the smallest behavioral risk.
2. **Cosmetic-only cleanup.** Adjust wrapping and copy but leave the disabled empty commit and duplicate entry guidance. This is smaller but leaves the main empty-state dead end intact.
3. **Full estimate workspace rebuild.** Move to the broader edit-first canvas and customer storefront immediately. That depends on canonical long-text, draft, quote, and change-order work and is disproportionate to this UI/UX pass.

## Signature brief

- **Product metaphor:** a field-service instrument that moves a real job from diagnosis to customer approval.
- **Signature shell:** one native modal builder with a stable close/header, a single scrolling work canvas, and an integrated bottom commit region; customer mode keeps staff chrome out.
- **Signature panel language:** warm paper sections and bounded line-item/option sheets, with hierarchy from type and spacing rather than nested floating cards.
- **Signature control:** quiet field wells and neutral selected chips, one ink commit per decision, 44pt staff targets and 56pt customer targets.
- **Signature type:** Inter 400/500 staff roles, tabular money, and the existing larger customer-facing type floor; no essential text truncates to fit the artboard.
- **Signature moment:** the technician's rolling estimate becomes the customer's explicitly selected, reviewable choice without losing the exact scope or amount.

Generic patterns removed: repeated helper copy, a disabled button used as an empty-state label, metadata competing with the task, equal visual weight for primary item entry and secondary shortcuts, and cards around groups that contain only one row.

## App-wide minimalist hierarchy

Keep the repository's Inter 400/500 roles, SF Symbols, warm tokens, native navigation, accessibility targets, and customer type floors. Minimalism comes from information structure, not smaller text or fewer capabilities.

- **One explanation per task.** Remove repeated instructions and captions that restate the control beside them. Validation and unavailable-state explanations remain beside the affected work.
- **Panels have a job.** Multi-row records, editable line items, and customer option choices retain a single integrated panel. A one-row group uses the canvas with the same row geometry and hit target.
- **Secondary actions stay quiet.** Copy a past estimate and Add option become plain icon/title/chevron rows without a bordered card. Their actions, accessibility names, and 44pt targets remain.
- **Progressive disclosure stays predictable.** Do not move frequent actions into menus or remove any existing destination, filter, status, action, or recovery path.
- **Density follows the task.** Keep operational lists compact and readable; keep customer-facing choices spacious. No fixed-height clipping, added animation, new accent colors, or decorative simplification.

The first shared applications are Jobs and Customers singleton sections, Schedule groups with one visit, and the singleton Account and Notifications groups in Settings. The same rule may extend to other existing `PaperRowsCard` / `paperRowsCardSlice` consumers after their rendered groups are checked; defaults preserve framed behavior until a screen opts in.

## Technician builder design

Keep the existing `NewEstimateView` state ownership and save/recovery pipeline.

- Split header metadata into stable, wrapping lines: job/customer identity first, draft/time second. Preserve all current facts while reducing their competition with the estimate name.
- Keep a persistent `Name` label and put `Your customer sees this` on its own quieter line. Keep the existing accessibility label and validation beside the field.
- Make `Line items` the section's explicit title. Keep inline price-book search and all five kind filters, with a visible scroll affordance and complete accessible labels. Do not replace filters with a menu.
- Keep Add item as the single manual/catalogue entry row. Remove its trailing `Price book or custom` caption at constrained sizes rather than truncating it; the row's accessibility value retains the full explanation.
- Show one concise empty-state instruction under Add item. Remove duplicate footer guidance.
- Replace the inert `Add an item to save` button with an enabled `Save estimate` commit that runs the existing `showProblems()` validation and places `Add at least one item` beside the line-items section. Busy, permission, member-price, uncertain-outcome, and recovery guards retain their current behavior.
- Keep `Save & present · amount` primary once valid content exists, with `Save draft` secondary. Preserve current totals, option range, discounts, copy-past-estimate, scan/paste, option authoring, and discard confirmation.
- Render Copy a past estimate and Add option as quiet unframed rows with their existing icons, labels, descriptions, chevrons, and actions. Remove only their independent card backgrounds/rims.

## Customer selection and review design

Keep `CustomerPresentationFlow`, issued-revision verification, and handoff authority unchanged.

- Preserve the option name, full total, savings, financing, description, and `See what's included` access.
- Make the entire option card's selection state visually consistent: neutral selected fill/rim, a check and `Selected`, retaining one combined VoiceOver selection element rather than exposing duplicate choose buttons.
- When no option is selected, keep the review commit available as a guided action that focuses/announces the requirement instead of leaving an inert disabled button and repeated hint. No option is preselected and choosing still does not approve.
- Keep review, Back to options, Not today, signing, and exact approval retry semantics unchanged. The selected option and amount remain visible before consent.

## Data, errors, and recovery

No new persistence or API behavior is introduced. Existing local draft state, operation identity, tenant/customer/job/document scope, issued revision/hash checks, and server-confirmed outcomes remain unchanged.

Empty or invalid content produces inline field/line errors without discarding input. Permission loss, offline/unavailable states, member-price failure, stale/uncertain create results, review verification failure, and approval retry continue through their existing recovery UI. The pass must not turn a local selection into approval or a saved estimate into a sent/approved one.

## Acceptance evidence

- Regression tests reproduce the empty-commit dead end and unselected-review dead end before the fix, then prove validation/selection guidance works without bypassing existing guards.
- Focused estimate and customer-presentation suites pass, followed by the full `ThorbisTests` suite.
- Stock-control lint, contrast checks in all four appearances, and release-note validation pass.
- Device captures cover default and Accessibility Large text for New estimate, populated line entry, customer options, selected review, and signing in light mode; dark spot-checks cover New estimate and customer options.
- Jobs, Schedule, Customers, and Settings captures prove singleton groups are unframed, multi-row groups retain one integrated panel, every prior row/action remains reachable, and Dynamic Type does not introduce clipped essential text.
- VoiceOver snapshots expose all five filters, one clear Add item action, inline empty validation, selected option state, and the exact review amount.
- Add one user-facing What's new note. Record any unrun UI-provider, physical-device, remote-media, or full XCUITest qualification explicitly.
