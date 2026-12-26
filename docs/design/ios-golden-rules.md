# Thorbis iOS golden rules

Adopted by the user on 28 October 2026 for the entire iOS application, including
iPad adaptations. These rules govern new features, bug fixes, cleanup and review.
They describe the required direction; they do not certify existing implementation.

> Quiet chrome. Dominant work. One obvious next action. Place before database ID.
> System UI stays native. State is never hidden. Offline work is real work.

## Site values (25 December 2026) — the current look

The owner asked for the app to be "beautifully designed around design.thorbis.com" and for every
page to be more minimal without losing a feature. So the app takes the site's values
(design.thorbis.com/mobile-app, MA-04 to MA-15, and /money-and-flow) and keeps Paper's layouts and
Apple's native behaviour. Where this section and anything below disagree, this section wins.

- **Tokens** (`Theme.swift`). Dark: canvas `#0A0A0A`, panel `#171717`, cream type `#F7F4EE`.
  Light: canvas `#F7F4EE`, panel `#FDFCFA`, type `#201B14`. One accent, the site's blue retuned per
  theme (`#3561C9` light, `#4E7DE8` dark; `Theme.brandFill` `#3A6AE0` under white type). It marks a
  link, focus, a switch, a check, a count and the one live thing.
- **One commit, in ink.** `.inkCommit()` / `paperButton(tone: .ink)`: type-colour fill, inverse
  type, 50 tall, radius 12, 17/500. Never blue. Everything beside it is quiet: `quietFill` and a
  1px rim.
- **Chosen is neutral.** A chosen row, chip, day or place sits on `Theme.chosen`; never a blue
  wash. Chips use `.choiceChip(isOn:)`; a plain fact under a title uses `.factChip()`.
- **Type:** Inter 400 and 500 only, on 12, 13, 15, 17, 20, 24, 30 (`Theme.onRamp`). A place's title
  is 30/500, a record's 24/500, a section's 17/500, a label's 13/500. Nothing under 12.
- **Corners:** controls and fields 12, cards and sheets 14, chips capsules 28 tall (32 when they
  are pressed), circles for avatars and icon buttons.
- **Status is a dot and a word** (`StatusWord`, `StatusLabel`). The hue colours the mark only; the
  word stays body colour and the ground stays neutral, in rows, headers, banners and notices.
- **No lines between rows.** Space and the panel separate them. A 1px rim belongs to a field, a
  commit, a chip or a photo; a line may still mean something (a signature line, a timeline).
- **Fewer tiles.** A glyph stands on its own; it gets a tile only when it is a person, a company
  mark or something to press.

## Design direction (v2, 31 October 2026)

**Linear grammar on design.thorbis.com tokens.** The owner asked for "linear.app
mobile app and design.thorbis.com". Linear's mobile app sets the layout grammar
(quiet titles, circles, text tabs, grouped sections by space, property chips, a
composer, anchored popovers).
design.thorbis.com (`docs` copy: the site's text) is the law for tokens, depth,
controls, forms, words, places and states. "Linear grammar. Not Linear dress":
no Linear purple, no issue row, no status rings as decoration. The site says
"iOS is a tab bar and a stack". From 31 October to 18 November 2026 the owner
overrode that one rule with a side drawer; since 18 November the iPhone defaults
to Paper 18A's bottom bar again, with the drawer behind Menu and as a Settings
choice (rule 6). Everything below that predates v2 yields to these points where
they disagree:

- **Status is a word** (`StatusLabel`: a small mark in the hue, then the word).
  A row never shows colour without its word. Rows lead with the street (time in
  a tabular column); the status word sits in the subtitle or at the trailing edge.
- **Places:** a route for durable records; a modal (`ThorbisModalSheet`, a clean
  system sheet on the panel with detents, one of Paper's three headers, one ink
  commit in the pad) for one task; an anchored popover (`ThorbisMenu`) for one
  local choice — status, tech, payment method; a page's own ••• menu is a bottom
  sheet. Never pre-disable a commit: let them press it and say what is missing
  under the field; if it truly must be off, a sentence says why.
- **Depth:** Rest (the sheet is planar), Sink (fields and selects: `Theme.field`,
  a step off the card, inset, 1px rim — `fieldWell()`), the commit (ink, above), Overlay (menus and popovers only). There is no fifth.
- **Motion:** 120ms ease-out for menus, chips and segments; no bounce or stagger
  on routine work; the drawer and sheets may use the system spring; respect
  Reduce Motion. Haptics stay.
- **Words:** Job, stop, tech, truck, Dispatch, Arrive. Placeholders are examples
  ("Mike Reyes"); empty states name the one action.

Keep the [complete supplied guidelines](references/ios-field-management-guidelines-source.md)
as context, including their role tables, component specifications, entity model,
wireframes, flows, conflict policies, privacy guidance and quality targets.
Use the [implementation process](ios-implementation-process.md) on every change.
The source is preserved verbatim. Its imported citation markers are not resolved
source evidence; verify platform/API/version claims before relying on them.

### History

The site values at the top (25 December 2026) replaced both passes below. They stay as the
record; do not build to them.

#### Paper v2 (16 November to 25 December 2026)

The owner chose the "Thorbis Mobile" Paper files over the v2 design.thorbis.com values
("Swap to papers"). The port plan is [paper-v2-port-plan.md](paper-v2-port-plan.md).

- **Tokens** (`Theme.swift`) are Paper's. Light: canvas `#FAF9F6`, card `#FFFFFF`,
  sidebar `#F3F2EE`, type `#1A1A1A`. Dark: canvas `#1F1F1F`, card `#232323`,
  sidebar `#141414`, type `#EDEDED`. Brand `#2F6AFF` (`Theme.brand`; Paper's `#2F6BFF`,
  one shade off so white type on the commit holds 4.5:1), for selected, focus, switches
  and the one live thing. This is the iOS blue; the web keeps its own accent
  (`#3A6AE0`), and neither client is repainted to the other's. Status words use Paper's
  `-text` colours and marks use the plain hue. `Theme.ai*` is Paper's purple for AI help
  only. Eight Paper values are one shade off (1–4%), and five coloured words (dark brand
  text, destructive and AI; light success and warning) sit one step further from the ground
  so they hold 4.5:1 on a chip fill and a field as well as the canvas and card. With them
  `scripts/tests/contrast.py` passes with 0 failures; `Theme.swift` lists them.
- **Canvas:** every screen sits on Paper's `sidebar` tone (`Theme.background` =
  `#F3F2EE` / `#141414`) with grouped cards (`Theme.card`, radius 20) on top; Paper's own
  `background` (`#FAF9F6` / `#1F1F1F`) only frames the drawer in its mock-ups.
- **Type:** Inter 400 to 700 (`Theme.allowed` maps heavy and black to bold). Paper's own sizes
  (`Theme.onRamp`): 12 captions, 13 labels (Semibold section labels with the count at the trailing
  edge), 14 subtitles, 15 body, 16 rows, 17 / 22 sheet titles, 24 totals, and **34 Bold for every
  screen title**, list or record (27+ → 34, drawn bold). Three sizes are asked for by name where
  Paper draws them: `Theme.heading()` 28 Bold (a stop's street, "You're here", a pushed sub-page
  title), `Theme.display()` 44 Bold (dashboard and money heroes) and `Theme.paymentAmountFont()`
  52 Bold (the amount being collected).
- **Menus, sheets, confirms:** a page's own ••• menu is a bottom sheet (`ThorbisMenu(presentation:
  .sheet)`); row menus and selects stay anchored popovers. Sheets use one of Paper's three headers
  (`ThorbisSheetCloseStyle`): Cancel pill under the commit, a close circle, or a Done pill in the
  header. A destructive choice that needs a reason uses `thorbisConfirm(… reason:)`, never a system
  alert. Ask for a permission through `PermissionPrimerPresenter.ask` so the explainer comes first.
- **Controls:** the commit is a brand-blue pill, 50 tall, white 16 Semibold (`.inkCommit()`);
  the danger commit is the same pill in red. Secondary actions (Call, Text, Directions) are pills
  on the field fill. Header circles are 44 on the card; the create circle is brand blue. Segments
  sit in a card track (radius 11) with the chosen one raised (radius 9).
- **Separators:** a hairline (`Theme.hairline`, black 10% / white 8%) between rows
  inside one grouped card (`WellDivider`), inset to the row text. Never between
  cards, under a heading, or as a coloured side rail.

#### v2, 31 October 2026

- **Tokens** (`Theme.swift`): dark is the first drawing — canvas oklch 14.5%,
  panel 20.5%, cream type, a cool grey body, a dimmer marker. Light is the warm
  cream sheet (canvas `#F7F4EE`, panel `#FDFCFA`). One electric-blue accent
  (`Theme.brand`, oklch 55.8% 0.188 264.4: the web's accent `#3A6AE0`, which the
  web keeps; iOS now draws Paper's blue) for selected, focus and the one live
  thing — never a wash. Status hues are the site's success, error, info and
  warning, tuned in lightness only. Place marks are olive, forest, pumpkin, burnt
  and the accent mixed down. `scripts/tests/contrast.py` holds 4.5:1 text, 3:1
  marks, both themes and Increase Contrast, with 0 failures.
- **Type:** Inter Regular 400 and Medium 500 only (`Theme.allowed` maps heavier
  to 500). Staff screens use a compact ramp (`Theme.onRamp`): body and row titles
  15, supporting lines 14, chrome 13 Medium, captions 12, sheet titles 16–17,
  detail titles 24, root titles 26; money hero 30. Customer-facing presentation
  keeps its 17pt / 56pt floors through `Theme.customerFont`.
- **Depth (31 October):** Rest (the sheet is planar), Sink (fields and selects:
  `Theme.field`, one step darker, inset, 1px rim — `fieldWell()`), Lift (the ink commit: radius
  10, 1px rim, 1px light from above, 1px drop; press sinks), Overlay (menus and
  popovers only: the panel with a real shadow). There is no fifth.
- **No separators:** never a line between rows, under a heading or as a 1px box
  around a section, and never a coloured side rail. A 1px rim belongs only to a
  field, a commit, a chip or a photo. Tone, type and space separate things.
- **Places (31 October):** a route for durable records; a modal
  (`ThorbisModalSheet`, a clean system sheet on the panel with detents, 17pt
  Medium title, close circle, one ink commit in the pad) for one task; an anchored popover (`ThorbisMenu`) for
  one local choice — status, tech, payment method, the ••• overflow. Never
  pre-disable a commit: let them press it and say what is missing under the
  field; if it truly must be off, a sentence says why.

## Authority and consistency

1. **Give each source a clear job.** Thorbis owns operational vocabulary, content
   hierarchy, semantic tokens and truthful work states. Paper Thorbis Mobile owns
   the referenced layouts. Apple owns native navigation, controls, permissions,
   accessibility and platform behavior. Linear Mobile is a reference for density,
   grouping and progressive disclosure. Security guidance reinforces server
   authority and privacy. Do not invent a blended visual skin.
2. **Keep one app and one component language.** Adapt role priorities through
   capabilities, scope, filters and saved views. Reuse shared components and state
   vocabulary across every feature; do not build a different mini-app per role.
3. **Keep every feature reachable.** Simplification changes hierarchy and
   disclosure, not capability. Keep frequent work direct; put secondary/advanced
   details behind labelled menus, disclosures or sheets. Do not add a menu step
   to a frequent action just to make the screen emptier.
4. **Respect canonical ownership.** The Swift app is a thin client of existing
   domain/API contracts. Client permissions are presentation, never authorization.
   Preserve tenant, object, capability, revision and relationship checks. Example
   entities, capability names and endpoints in the supplied research are concepts,
   not permission to replace actual contracts or invent server fields.

## Field workflow and navigation

5. **Design for the person beside the work.** Each main field screen should make
   place, problem, next action and saved/sync state understandable immediately.
   Lead job identity with the real address/place when available, then the problem;
   time, technician and status support it. Keep database IDs secondary. Never
   fabricate an address, ETA, coordinate, unread count or operational fact.
6. **Keep navigation shallow and native.** Use system tabs, navigation stacks,
   back/swipe-back, sheets, search, safe areas and adaptive window behavior.
   Jobs/Today is the field-work home direction; Current/Arrive, Inbox and Search
   are meaningful destinations. Preserve existing routes while deliberately
   aligning navigation; the sample tab diagram is not a completed migration.
   *Current (Paper 18A, shipped 18 November 2026):* iPhone defaults to the Paper
   18A bottom bar (`PhoneTabBar`): a Search circle, a pill of four icon-only places
   for the role (technician and office: Schedule, Jobs, Customers, Inbox; owner:
   Home, Schedule, Jobs, Money), then Menu (three lines), which opens the drawer, and the
   account circle. Settings › Menu and start screen › Navigation offers the side
   drawer alone; iPad keeps its sidebar. Roots keep `DrawerMenuCircle` only in
   sidebar mode. DEBUG previews and UI tests run the drawer unless launched with
   `--paper-preview-nav bottom` (`TabBarUITests` covers the bar). The drawer
   described below is the one Menu and the sidebar choice open.
   *Redesign, 31 October 2026 (drawer, simplified after build 125; superseded as
   the default on 18 November):* the iPhone navigated with a side drawer in the
   style of the Claude and ChatGPT iOS apps; the floating tab bar and the More
   screen went. In sidebar mode, roots lead their header with a round menu circle
   at top left (their own circles — filter, + — stay right).
   *Cream sheet, 1 November 2026 (C-Job, build 140):* pushed screens (job,
   customer, estimate, invoice, …) show the round Back circle alone at top left, with
   no menu circle beside it; the drawer opens from the place's root. An edge swipe
   opens the drawer on roots only; on a pushed screen it stays Back. Sheets, full-screen covers and customer mode never
   show the circle. Picking a place opens it (the place showing returns to its
   root); every place keeps its own stack, so a job left open is still there when
   the person comes back. The drawer is about 80% of the screen and pushes the
   place right as a slightly dimmed card with the device's corner radius, a soft
   shadow and a hairline edge in dark mode, on a gentle spring (Reduce Motion
   fades). *v2:* the drawer was an owner-approved exception to "iOS is a tab bar
   and a stack" until the bottom bar returned as the default; it wears the v2
   tokens — the panel tone, a modest 17pt Medium business name, Medium place
   words in body grey that lift to cream for the place showing, and place marks
   in soft hues, outlined at rest and filled for the place showing (no wash on
   the row). Keep it calm — it lists only: the business name (one
   line) and a search circle; at most five places for the person's role (no
   header; about 44pt rows) — technicians Today, Jobs, Customers, Inbox; office Schedule, Jobs,
   Customers, Money, Inbox; owners Home, Jobs, Customers, Money, Inbox (Home
   carries the day, so the schedule sits under All places rather than a second
   "today" row); then "All places", which folds every other place and the records
   kept on this phone in and out in place (16pt words, remembered on the phone).
   Places pinned in Edit menu join the list while it has room and only then form
   a small Pinned section. Recents lists up to five jobs and customers as plain
   words, with a `StatusLabel` (mark and word) only on a job under way. Only two dots exist: unread
   Inbox, and saved work that needs the person (on the gear); the menu circle wears
   a dot for either. At the bottom a 48pt ink "New job" capsule (long press for
   the other creates) sits left and a gear circle right (business switcher, saved
   work, Add a business, Settings, Edit menu). The current job leads Today, and
   saved-work status stays on the screens' banner and the gear and menu circles'
   VoiceOver values — neither is a drawer row. At accessibility sizes the drawer
   is full width with its own close circle. VoiceOver: the circle reads "Menu",
   the open drawer is a modal group that the escape gesture closes, and focus
   moves to the drawer and back. iPad at regular width keeps its sidebar.
   **2026-11-05 navigation update:** The owner asked for the sidebar to follow
   Thorbis web's organization. Show native personal destinations first, then
   Work, Customers, Money, Reports and Operations, with other native tools in
   Other. Keep device-only records under On this phone, and retain role access,
   pins, hidden items, custom order and the person's chosen startup screen. A
   customized global order is shown under Your places instead of being silently
   rearranged into groups. Label message drafts as stored on this phone.
   Do not imply that device-only records are synced or add destinations that
   have no native implementation.
   **Web hierarchy correction:** Workspace names are actionable rows, not static
   headings. Multi-page workspaces reveal indented destinations when active;
   a workspace with one available destination shows that destination directly.
   Favorites and Recent can be collapsed independently. Preserve saved global
   order in the Your places disclosure and distinguish device-only records.
7. **Match the surface to the task.** Durable job/customer/site/equipment/document
   records belong in navigation destinations. Assignment, payment and completion
   are focused transactions. Small local choices use native menus/pickers;
   contextual information uses a sheet/inspector. *v2:* one local choice is an
   anchored popover (`ThorbisMenu`), one task is a modal sheet (`ThorbisModalSheet`). Use full-height editing when
   text entry needs room. Maps supplement a usable list.
8. **Give each step one dominant action.** Keep the action, consequence and amount
   clear. Preserve its label and geometry during progress. Secondary actions stay
   quieter. Guided work is sequential but escapable; ordinary Back remains native.
   Never auto-advance a reader or make a required action gesture-only.
9. **Use planar work surfaces.** Establish hierarchy through alignment, proximity,
   type and spacing before borders, shadows or cards. Group lists rather than
   creating an equal-button dashboard. Reserve cards for bounded objects such as
   media or a financial summary. Status is always a word, with color/symbols as
   reinforcement. Keep list scope, filters, position and saved views on return.
   *Superseded by the site values (25 December 2026):* grouped sections are the norm — a 13pt
   Semibold section label with its count at the trailing edge (`SectionHeader`)
   above rows on one card (`Well`, `Theme.well`, radius 20), with a hairline
   (`WellDivider`) between rows inside the card, inset to the row text, never
   between cards or under a heading. Rows lead with the street and carry the
   status as a word with its small mark (`StatusLabel`); a record's header carries
   one `RecordStatusBadge`. Avatars (`InitialsAvatar`) are allowed. *Superseded:*
   the 31 October v2 note (radius 14, no line between rows, property chips with a
   1px rim).

## Visual and interaction system

10. **Use semantic tokens and shared components.** Keep light, dark, system,
    increased-contrast, disabled and focus states consistent. Use the existing
    Thorbis palette and official logo. The 4/8/12/16/24/32/48 spacing rhythm and
    approximate content radii are semantic guidance, not scattered constants.
    Respect native margins and Paper geometry; document a needed adaptation.
    *v2, 31 October 2026 — supersedes the earlier neutral palette:* the
    design.thorbis.com tokens above (Linear dark greys, the warm cream light
    sheet, one blue accent, olive/forest/pumpkin/burnt place marks),
    weights 400 and 500 only, and the compact staff ramp with no 34pt step. Status
    hues (`Theme.status*`) each have a mark colour, a text-safe colour and a
    tinted surface. `scripts/tests/contrast.py` and `AppearanceTests` hold every
    text token at 4.5:1 and every mark at 3:1 in light, dark and Increase Contrast.
    *Paper v2, 16 November to 25 December 2026:* Paper's palette, weights up to 700, the 34pt
    root title and in-card hairlines replace the v2 values (see the top section).
11. **Let system chrome be system chrome.** Use native typography and geometry in
    tabs/toolbars/navigation. Use accessible Inter and the existing money/mono
    styles in content. Liquid Glass belongs to supported system navigation/action
    chrome; do not coat static forms/cards in glass or imitate unavailable APIs.
    Our sheets and popovers set `presentationBackground` to the panel, so iOS 26
    never wraps them in glass.
    *User direction, 30 October 2026:* navigation and action buttons use Thorbis
    custom controls, not the system's default buttons — the round back
    (`ThorbisBackButton` via `thorbisDestination`), round icon circles
    (`PaperCircleButton`/`PaperCircleLabel`, `ThorbisMenu`) and the text pill
    (`ThorbisToolbarItem` + `ThorbisBarButtonStyle`) for Done/Cancel/Save. System
    navigation behaviour stays native: the navigation bar, swipe-back, sheets and
    their dismissal. Do not add stock bar buttons or `ToolbarItem` without the
    Thorbis wrapper.
12. **Scale and reflow.** Use Dynamic Type and semantic text styles/metrics;
    never transplant fixed desktop 12/13/14px type into essential phone content.
    Keep the same information architecture across appearances, phone widths and
    iPad windows. Descriptions and important text wrap; reserve media geometry.
13. **Keep targets comfortable.** Staff controls have at least 44pt nonoverlapping
    hit regions. CustomerPresentation retains its stronger 56pt target floor,
    17pt smallest text, 20/22pt body and 34/40pt totals. Use current shared styles
    rather than shrinking them to match a static screenshot.
14. **Use native symbols and restrained feedback.** SF Symbols are the default;
    give icon actions accessible names and consistent optical weight. Preserve
    system transitions. Custom microstates should be fast and purposeful, honor
    Reduce Motion and avoid ornamental delays. Combine words/visuals and optional
    haptics; no toast or haptic alone proves a consequential operation succeeded.
15. **Make access and language first-class.** Test VoiceOver order, Voice Control
    names, focus restoration, large text, Increase Contrast, Reduce Motion and
    alternatives to color/maps/gestures. Use String Catalogs and locale-aware
    dates, currencies, units, addresses and plural forms. Localize full sentences
    and support RTL; keep machine timestamps/codes normalized internally.

## Offline, data and recovery

16. **Make cached work useful immediately.** The target architecture is a durable
    tenant/actor-scoped local read model with a transactional mutation outbox.
    Where a workflow is not yet supported offline, say so honestly. Do not claim
    an offline implementation from a memory cache, spinner or optimistic label.
17. **Make saved state truthful.** Local saved, queued, sending, server-confirmed,
    stale, partial, failed, conflicted, authentication-expired and offline are real
    states. Pending completion says “Done locally · Sync pending”, not simply
    “Done”. Never present an unloaded history as empty or zero.
18. **Keep writes recoverable and idempotent.** Reuse canonical stable operation
    IDs, revision preconditions, durable receipts and retry semantics. Persist
    local work and its pending operation atomically where the domain supports it.
    Do not change an uncertain payment's idempotency identity during a retry.
    Use cursor/delta synchronization and bounded payloads, not full-workspace
    downloads as a substitute for a defined sync contract.
19. **Resolve the actual conflict.** Preserve notes/photos and nonconflicting
    work. Explain the changed fact and required choice. Append independent
    evidence where safe; version-check contacts, assignment and financial edits;
    let the server validate status transitions. Signed evidence is immutable.
    Do not silently use last-write-wins for consequential records.
20. **Treat background work as opportunistic.** Use supported background tasks
    and transfer APIs without assuming exact execution times. Record metadata and
    attachment transfers have separate durable progress. Captured media appears
    locally with an upload state, survives interruption and remains job-bound.
21. **Put recovery beside the failure.** Field error beneath the field, row retry
    beside the object, persistent page banner for offline/partial state, focused
    transaction recovery for payment failure, and proper sign-in recovery for an
    expired session. Name the next useful action. Preserve drafts and work across
    transient failure; do not hide information behind a generic error toast.

## Customer documents, money and evidence

22. **Hand over only the current job.** Customer mode exposes every verified
    estimate and invoice for that job, with all-document overviews, explicit
    navigation and swipe convenience. Let the customer select and approve
    multiple independent estimates in one continuous handoff. Keep already
    approved estimates visible without approving them again; retain each
    document's required review, signature and consent. Complete package choices
    within one estimate retain their own selection rules. Show each invoice's
    own dated payments/refunds, original discount/credit descriptions, total,
    paid amount and remaining balance. Keep separate documents and complete
    package choices distinct; do not imply their totals are automatically one bill.
23. **Keep customer decisions explicit.** Show exactly what is being accepted and
    the full price before consent/signing. Use current issued revision/hash and
    canonical server quote/acceptance where required. Choosing an option or extra
    is not approval. No preselected extras; a change invalidates prior review and
    consent. Retain Back, Not today, clear confirmation and authenticated staff
    hand-back. Keep signature drawing outside document-swipe navigation.
24. **Preserve financial authority.** Use checked integer minor units and labelled
    amounts. Distinguish discounts from credits and received payments from new
    collections. Verify exact invoice/tenant/history identity and reconciliation;
    partial/refunded/pending/failed are distinct states. No false success, duplicate
    charge or client-authored billing authority. Offline money/signing is permitted
    only under an existing verified domain contract. Tap to Pay and other provider
    gates remain in force until separately qualified.
25. **Keep evidence immutable and private.** Bind signatures to signer, exact
    document/version, timestamp and audit context. Keep costs, margins, internal
    notes, provenance, provider IDs and other jobs out of customer mode. Payments,
    signatures and important state changes need durable server evidence, not just
    transient presentation. Validate jurisdiction-specific requirements separately.

## Capture, privacy and quality

26. **Keep forms purposeful.** Persistent labels, appropriate keyboards,
    optionality, example placeholders and inline validation on blur/commit. Small
    choices stay small; large technician/customer sets get searchable selection.
    Reuse real system capabilities rather than asking for avoidable manual input.
27. **Request permission when needed.** Camera for Take photo, system Photos
    picker for choosing media, microphone only for audio/video, notifications
    after their value is clear, location When In Use by default and precise/Always
    access only for a justified supported workflow. Denial has a usable recovery
    path. No broad permission bundle at first launch.
28. **Protect data through its lifecycle.** Keychain for small secrets; protected,
    minimized local business data; ATS-compatible transport; bounded media URLs;
    authoritative server authorization/audit; session revocation and cache/outbox
    cleanup under the existing policy. Never replace actual Better Auth/session
    contracts with the source's conceptual OAuth example merely for consistency.
29. **Interrupt sparingly and measure privately.** Notifications name a meaningful
    assignment/schedule/message/approval change and lead to durable in-app state.
    Live Activities represent active time-bounded work. Analytics measure workflow
    health and failures; exclude names, addresses, notes, photos, signatures,
    tokens and unnecessary precise location. Keep logs redacted and privacy
    disclosures aligned with actual collection and included SDKs.
30. **Make performance measurable.** Target cached Today usefulness < 500ms,
    cached job opening < 300ms, local status feedback < 100ms, local search < 100ms,
    thumbnail feedback < 500ms and healthy sync acknowledgement around 2s without
    blocking local work. These are product targets, not Apple requirements or
    measured achievements. Profile representative devices/data, scrolling,
    lifecycle, battery and memory; use available diagnostics appropriately.
31. **Prove behavior and presentation.** Use relevant unit, persistence, sync,
    API/authorization, native journey, accessibility, localization, network-chaos,
    lifecycle and permission tests. Test representative many-record datasets,
    sunlight/one-handed field use and supported phone/iPad sizes. Automated audits
    complement manual assistive-technology/device checks.
32. **Ship honest, useful increments.** Record what changed, bugs reproduced/fixed,
    screenshots, checks, gaps and release risks. Add user-facing release notes.
    Upload useful verified TestFlight batches; verify processing and intended
    tester access. Build/test/merge/upload/exposure are different facts. Never call
    the entire app complete from one screen, preview or passing test suite.

## Applying research to this repository

- Platform/version claims in the imported source, including iOS 27 wording, are
  research claims to verify against official documentation and the installed SDK.
  They do not raise the deployment target or authorize dependency changes.
- The source's sample data models, wrapped error JSON, sync endpoint, auth flow,
  role/capability names and framework options are illustrative. Preserve actual
  domain owners, schemas, Better Auth, RFC9457 problems and guarded commands.
- General 44pt/16pt/approximate-radius guidance never lowers a more specific
  accessible customer rule or replaces a measured Paper/shared native component.
- Existing unsupported fields, offline workflows and unqualified payments stay
  explicit gaps, with accountable follow-up; do not draw working-looking controls
  or claim conformance before implementation and verification.

The full reference remains available for details. A future deliberate change to a
golden rule updates this document, its process and affected shared components in
the same review; avoid accumulating conflicting instructions in feature files.
