# Field Technician Workflow Research: ServiceTitan, Housecall Pro, and `design.thorbis.com`

Date: 2026-12-27\
Scope: `thorbis-ios` technician end-to-end field progression (dispatch → arrival → inspection/photos → estimate & materials → customer presentation & signature → perform work & mid-job materials → invoice & payment → closeout).\
Authority: `Thorbis-TanStack/contracts/design/{mobile-app,job-screen,technician-flow,estimate-builder,customer-presentation,money-and-flow,offline}.md` (2026-12-25 Site Values), `thorbis-ios/docs/design/ios-golden-rules.md`, and verified backend routes in `Thorbis-TanStack/services/api/src/routes/manifest.ts`.

---

## 1. ServiceTitan Field Mobile App — End-to-End Technician Progression

Primary sources:
- [ServiceTitan Mobile cheat sheet](https://help.servicetitan.com/mobile/docs/servicetitan-mobile-cheat-sheet)
- [Build and sell estimates in ServiceTitan Mobile](https://help.servicetitan.com/docs/build-sell-estimates-in-servicetitan-mobile)
- [Use Pricebook in the ServiceTitan Field Mobile App](https://help.servicetitan.com/how-to/use-pricebook-in-the-servicetitan-field-mobile-app)
- [Collect a payment on ServiceTitan Mobile](https://help.servicetitan.com/mobile/docs/collect-a-payment-on-servicetitan-mobile)
- [Field mobile app cheat sheet](https://help.servicetitan.com/mobile/docs/field-mobile-app-cheat-sheet-1)
- [Presenting options](https://www.servicetitan.com/field-service-management/presenting-options)

### Observed Workflow Stages
1. **Dispatch / En Route:** Tech reviews the assigned call (job summary, special instructions, customer history, location info, pinned notes, call recordings) and taps **Dispatch** (or self-dispatch) to notify the office and start travel timestamps.
2. **Arrive & Arrival Forms:** Tech taps **Arrived** to stamp arrival time on the office timeline and completes required arrival/safety forms or checklists if configured by the business.
3. **Inspection Photos, Videos & Markup:** Tech taps **Add** on the job to capture site photos/videos (or uses Phone Capture links from a personal phone) and uses drawing/markup tools to highlight defects, leaks, or data plates. Media syncs directly to the job's Files tab.
4. **Build Estimates (Good / Better / Best) & Pricebook Materials:** From the job's **Estimates** tab, tech selects pre-grouped **Proposal Templates** (e.g., Good, Better, Best) or builds a custom estimate, browsing Pricebook categories (`Services`, `Equipment`, `Materials`), adjusting quantities, showing member vs. non-member pricing, and marking one tier **Recommended**. Note: multi-level category trees and a separate "View items" tray require 4–5 taps per item.
5. **Customer Presentation Mode & E-Sign:** Tech taps **Present** to show options side-by-side (horizontally scrollable on phone, up to 3 across on tablet) with thumbnails/photos and warranties. (ServiceTitan's sales playbook recommends hiding prices first to build value, though Mobile Presentation Mode displays totals and membership savings.) Customer selects an option, reviews the Customer Authorization, signs on-screen, and tech taps **Accept**.
6. **"Perform Work Now" vs. "Perform Work Later" Conversion:** Immediately after signature, ServiceTitan prompts the tech:
   - **Perform Work Now:** Pushes sold estimate line items directly onto the active job's invoice. (Mis-tapping "now" cannot be undone safely by deleting invoice lines; the tech must call the office.)
   - **Perform Work Later:** Leaves the sold estimate for the office to book as a separate follow-up job.
7. **Perform Work, Add Mid-Job Materials & Forms:** Tech adds extra tasks, equipment-servicing links, or materials from the Pricebook onto the active invoice (`+ Add Items`), records truck stock/requisitions, fills out required completion forms, and attaches after photos.
8. **Collect Payment:** Tech taps **Pay** on the invoice, chooses payment type (card/debit/check/cash/mobile wallet), defaults to Full balance (or enters partial amount), processes charge, captures card signature, and emails/prints receipt.
9. **Closeout Validation Gate & Follow-Up:** Tech taps **CLOSEOUT → Complete the Job** (with a secondary confirm dialog). ServiceTitan blocks completion if required forms, customer signatures, equipment details, or empty estimates remain unresolved, and offers **Book Follow-up Job** from the closeout screen.

---

## 2. Housecall Pro Mobile App — End-to-End Technician Progression

Primary sources:
- [Scheduling, dispatching and taking payments](https://help.housecallpro.com/en/articles/4711949-scheduling-dispatching-and-taking-payments)
- [What's new in estimates](https://help.housecallpro.com/en/articles/14831533-what-s-new-in-estimates)
- [Line items on jobs and estimates](https://help.housecallpro.com/en/articles/7119803-line-items-on-jobs-and-estimates)
- [Price Book materials guide](https://help.housecallpro.com/en/articles/5456326-price-book-materials-guide)
- [Estimates, approvals and signatures](https://help.housecallpro.com/en/articles/918072-estimates-approvals-and-signatures)

### Observed Workflow Stages
1. **On My Way:** One-tap button triggers drive-time tracking and automated customer SMS/email notification with ETA window.
2. **Start Job:** Switches time tracking from drive to active on-site work time.
3. **Pre-Service Photos, Notes & HCP Cam:** Tech taps **Attachments (+)** → Camera (HCP Cam) for multi-photo/video capture with drawing, arrows, text overlays, and timestamps. Housecall Pro separates customer notes, job notes, and address notes (on mobile, customer/address notes sit behind the customer record). Photo Reports group Before and After galleries for customer sharing.
4. **Estimates on Jobs & Multi-Option Proposals:** Tech creates estimates directly inside an ongoing job without losing place, adding **Good / Better / Best** options (via "Add new option" or "Copy option") with a shared Summary of Work.
5. **Add Services & Materials from Price Book:** Under **Line Items**, HCP separates **Services** and **Materials**, opening directly on favorites and frequently used items (up to 30) plus visual Price Book search and custom ad-hoc entry. Limitation: HCP lacks drag-to-reorder and a customer-facing switch to roll materials into a single total line.
6. **Present & On-Device Signature:** Tapping **Present** launches a clean client-facing Sales Proposal view with option descriptions, line-item photos, and pricing. Tapping **Approve** in the top bar opens finger-signature capture with Clear, linked Terms & Conditions, and **Done signing**.
7. **Approve & Copy to Job:** Once approved (in person or online), **Copy to Job** transfers approved option line items directly into the job and its invoice without retyping. (Multi-option estimates with multiple approved options must be copied individually.)
8. **Finish, Review Invoice & Collect Payment:** Tech finishes checklist items and taps **Finish**, reviews the generated invoice, taps **Pay** (card, connected reader, Tap to Pay on Mobile, ACH, cash, check, or text/email payment link), sends a digital receipt, and marks the job paid.

---

## 3. Thorbis `design.thorbis.com` Decision Matrix

Cross-referenced against `Thorbis-TanStack/contracts/design/`:
- `mobile-app.md` (`MA-01..MA-23`) — tokens, 2-weight Inter ramp (`12/13/15/17/20/24/30`), ink commits, no row hairlines, neutral chosen state, sheets/segments/empty/error.
- `job-screen.md` (`JS-01..JS-14`) — reading-only Overview, grouped `•••` menu, separate access rows, booking call, contacts, equipment, visit counts.
- `technician-flow.md` (`TF-01..TF-12`) — one next step in bottom bar, ≤13-tap happy path, showing = sending, issue + collect, money-aware wrap up.
- `estimate-builder.md` (`EB-01..EB-14`) — inline offline forgiving Price Book search, kind chips, continuous tap-add, Work & Materials groups, inline edit, drag reorder, undoable delete, `Show on estimate` toggle.
- `customer-presentation.md` (`CP-01..CP-18`) — 80-year-old arm's-length test, `17/20/24/34pt` floor (`22/28/40pt` iPad), `56pt` min target, prices always visible, plain spoken words (no "cart" jargon), selection ≠ approval, explicit handback.
- `money-and-flow.md` (`MF-01..MF-14`) — 4 money sizes (`Hero 34/40`, `Total 24`, `Row 15`, `Line 15`), tabular ink digits, rolling changes, ≤3 taps, one sheet level.
- `offline.md` (`OF-01..OF-13`) — local-first saving, honest "waiting to sync" states, single status line, refused-file completion exception.

| Workflow Stage | ServiceTitan / Housecall Pro Practice | Thorbis Decision | Rule Basis |
| --- | --- | --- | --- |
| Visit status progression | Fixed sequence (`Dispatch/OMW → Arrived/Start → Finish`) with timestamps | **Adopted**: `On my way → I've arrived → Start work` in one ink bottom bar, offline-queueable via `jobs.progress` | `TF-02`, `TF-03`, `OF-01`, `JH-01..JH-04` |
| Access codes & site warnings | Pinned notes, address notes often buried behind customer record (HCP) | **Adapted**: Show directly on Driving, Arrived, and Job Details as **separate fact rows** (Gate code, Alarm code, Dog, Parking) with mono values & copy | `JS-07`, `JS-14` |
| Pre-work & completion photos | Capture right from job, markup, Before/After grouping, show during presentation | **Adopted**: Capture directly over Field Mode (no jump to Activity tab), smart stage defaults (Before/After) + quick trade tags (`Issue`, `Equipment`, `Completed Work`, `Material`), customer-safe photo gallery in Customer Mode | `JS-12`, `CP-12`, `OF-13` |
| Price Book & adding materials | Multi-level category trees + tray (ST); Services/Materials split + frequent items (HCP) | **Adapted**: Inline offline forgiving search (`<50ms`), 5 kind chips, Favorites/Recents first, continuous tap-add (`× N`), Work & Materials groups, drag reorder, `Show on estimate` switch, single-sheet Scan/Paste/Price book | `EB-01..EB-14`, `MF-11` |
| Good / Better / Best options | Pre-built/copied tiers on one estimate | **Adapted**: Author options directly inside `NewEstimateView` (creates with `options`, then links to job via idempotent `/link` route) | `EB-09`, `CP-01..CP-08` |
| Customer presentation & jargon | Hide prices to avoid sticker shock (ST); Sales Proposal w/ line photos (HCP) | **Adapted / Rejected ST price-hiding**: Always show total & line prices clearly, enforce `17/20/24/34pt` & `56pt` target floor, **no "cart" jargon** (`Selected`, `Choose this option`, `See what's included`, `Review your choice`, `Back to options`), customer-safe job photos | `CP-02`, `CP-04`, `CP-05`, `CP-07..CP-12` |
| Draft send vs. show in person | Separate Send + confirm before showing | **Adapted**: On site, showing IS sending — issues draft revision & enters Customer Mode in one tap | `TF-05` |
| Post-approval prompt | "Perform work now or later?" dialog (ST) | **Rejected**: Office schedules future work; approval keeps tech in **Working** so timer, photos, checklist, and mid-job materials remain right there, with explicit `Create invoice` CTA and `Working ↔ Wrap up` switching | `TF` Not Allowed, `TF-06` |
| Mid-job materials & invoice edits | `+ Add Items` on active invoice (ST/HCP) | **Adopted**: `Part or material` in `JobAddSheet` & `Working` tiles opens draft estimate (if unapproved & no invoice), draft invoice, or revised issued invoice (`Copy from price book` as custom line when revising) | `TF-07`, `EB-06` |
| Post-payment handoff | Jump straight to paid / next stop | **Adapted**: Always keep **Finish job** as primary commit until current job is actually `completed`; only offer `On my way to <next stop>` once finished | `TF-06`, `TF-09` |
| Closeout validation & recovery | Blocks completion with double confirm (ST); checklist blocks Finish (HCP) | **Adopted / Adapted**: Single closeout evaluator (`GET /v1/jobs/{id}/closeout`), inline 1-tap `Add note`, `Add photo`, `Sign`, `Confirm`, and `Unpaid disposition` directly on Wrap up / Closeout | `TF-09`, `MA-08`, `OF-02` |

---

## 4. `thorbis-ios` Before / After Gap Audit & Tap-Count Table

### Happy-Path Technician Tap Count (`TF-12`: budget ≤ 13 taps)
| Step | Pre-existing Build (before TF) | Current `t3/ios-polish-alpha-audit` (before this pass) | After This Pass |
| --- | --- | --- | --- |
| Visit (`On my way → Arrived → Start`) | 3 | 3 (but photo capture kicked tech to `Activity` tab) | 3 (photo & note sheets stay in Field Mode) |
| Estimate + Price Book to Customer | 7 | 4–6 (`NewEstimateView` → picker sheet → options needed 2 editors) | 3 (inline search + inline options + `Save & present`) |
| Return from Approval | 2 | 0 (bug: auto-jumped to `Wrap up`, hid `Working` tiles) | 0 (stays in `Working` with `Create invoice` commit + `Working ↔ Wrap up` toggle) |
| Invoice Created & Issued | 5 | 3 | 3 (or 2 via `Issue and collect payment`) |
| Payment Collected | 3 | 2 (bug: `"On my way"` superseded `"Finish job"`) | 2 (`Finish job` always primary until job is completed) |
| Wrap Up / Signature / Complete | 4 | 3–5 (signature box bounced to `InvoiceDetailView` → `•••`; missing closeout action buttons) | 2 (direct `SignatureCaptureSheet` + inline closeout recovery buttons) |
| **Total (single scope, card)** | **24** | **15–19** | **13** |

### Key Gaps Resolved in This Pass
1. `fieldWrapsUp` no longer auto-exits `Working` when an estimate is approved; techs keep timer, Pause, capture tiles, and live `Estimates & invoice` card until explicitly moving to `Wrap up` (with 1-tap `Working ↔ Wrap up` step chips).
2. Bottom ink commit obeys `TechJobFlow.nextStep` directly in `Working` and Full Details instead of collapsing commercial steps into `"Wrap up · N left"`.
3. `Customer sign-off` opens `SignatureCaptureSheet` directly on `JobDetailView` (resolving/ensuring completion invoice and reusing offline queue/authorization logic).
4. Post-payment `paidFooter` keeps `Finish job` primary while the current job is still open (preventing stranded `in_progress` jobs).
5. `addPart()` avoids hijacking `TechJobFlow.nextStep` before approval by targeting an existing draft estimate first; opens `InvoiceLineEditorView` directly for draft AND revisable issued invoices; adds `Part or material` to `JobAddSheet`.
6. Photo and note capture stay inside Field Mode via overlays/sheets without switching `selectedTab` to `Activity`.
7. `JobAccessBanner`, `accessCard`, and `drivingCallCard` split Gate code, Alarm code, Dog, and Parking into separate `JS-07` rows with individual copy actions; `drivingCallCard` adds 1-tap `Text`; floating pills get solid `Theme.background` backing; `RelatedRow` wraps cleanly instead of clipping right-edge pills.
8. `NewEstimateView` adds inline offline Price Book search + 5 kind chips, removes decorative non-interactive pills, replaces unlabeled save icon with labelled commit/secondary actions, eliminates `AddMaterialsSheet ↔ PriceBookCartPicker` double-sheet bounce, and supports direct Good/Better/Best option authoring.
9. `CustomerPresentation` enforces `CP-05` (`17/20/24/34pt` phone, `17/22/28/40pt` iPad, `56pt` min target), removes all `"cart"` jargon (`Selected`, `Choose this option`, `See what's included`, `Review your choice`, `Back to options`), replaces `CustomerCartBar` with full-width ink commit, adds customer-safe job inspection photos (`signature`/`document`/archived excluded), and removes duplicate `$340.00` on `JobEstimateHandoffView`.
10. `MediaCapture` inherits `stage` in Burst mode and adds quick trade tags (`Issue`, `Equipment`, `Completed Work`, `Material`); `MediaView` replaces `"Date unavailable"` fallback and surfaces a 1-tap `Compare` chip when Before & After photos exist.

---

## 5. Backend API Truth Table (Strict Thin-Client Boundary)

All changes operate exclusively on existing routes in `Thorbis-TanStack/services/api/src/routes/manifest.ts` and `thorbis-ios/scripts/ios-endpoints.json`.

### Supported & Used in This Pass
| Capability | Existing Route(s) | Notes |
| --- | --- | --- |
| Job status progression | `POST /v1/jobs/{id}/progress` | Offline-queueable (`jobs.progress`) |
| Job notes | `GET/POST /v1/jobs/{id}/notes` | Append-only, offline-queueable (`jobs.addNote`) |
| Job media & tags | `GET/POST /v1/jobs/{id}/media`, `POST /v1/media/{id}/confirm`, `GET /v1/media/{id}/download`, `POST /v1/media/{id}/tags` | Supports 11 `SYSTEM_TAGS` (`Before`, `After`, `Issue`, `Completed Work`, `Equipment`, `Serial / Model`, `Damage`, `Existing Condition`, `Material`, `Warranty`, `Customer Approval`); `signature` reserved |
| Price Book search | `GET /v1/query?resourceId=price_book_items&purpose=collection&limit=200` | Cached offline on device (`PriceBookCatalog`) |
| Estimates & options | `POST /v1/estimates`, `POST /v1/jobs/{id}/estimates/{estimateId}/link`, `POST /v1/estimates/{id}/revise`, `POST /v1/estimates/{id}/send`, `POST /v1/estimates/{id}/approve`, `POST /v1/estimates/{id}/action-tokens` | `options` and `jobId` MUST NOT be sent together on `POST /v1/estimates`; create with `options` first, then call `/link` |
| Estimate → invoice | `POST /v1/jobs/{id}/completion-invoice` | Idempotent per job (no `/estimates/{id}/convert`) |
| Invoice editing & revisions | `POST /v2/invoices/{id}/lines`, `POST /v1/invoices/{id}/approved-estimates`, `GET /v1/invoices/{id}/revisions` | `invoice_revisions` is `general` |
| Invoice signature & issue | `POST /v1/invoices/{id}/authorizations`, `POST /v1/invoices/{id}/issue` | Signature offline-queueable |
| Payments & receipts | `POST /v1/invoices/{id}/payments`, `.../card-payments`, `.../pay-link`, `.../card-present-intents`, `POST /v1/payments/{id}/email`, `GET /v1/payments/{id}/document` | Cash/check offline-queueable |
| Closeout & checklists | `GET /v1/jobs/{id}/closeout`, `POST /v1/jobs/{id}/checks`, `POST /v1/jobs/{id}/complete`, `GET/POST /v1/jobs/{id}/checklist-runs` | `job_checklists` is `general`; checks/complete offline-queueable |

### Explicitly Unsupported by Backend (Deferred — Never Faked in Swift)
- Combined `options` + `jobId` in a single `POST /v1/estimates` request (handled cleanly via two-step create → idempotent link).
- Price Book item attachment on issued/paid invoice revisions (`POST /v2/invoices/{id}/lines` returns `409 invoice_revision_price_book_attachment_unsupported`) — iOS offers `"Copy from price book"` as custom manual lines with explicit notice.
- SKU, barcode, category, or product photo fields on `price_book_items`.
- Public customer-token job-media endpoint or `customerVisible` flag on `MediaAsset` — in-person Customer Mode reuses authenticated staff session filtered strictly to stored non-signature photos of the current job/org.
- Standalone `POST /v1/invoices` outside a job, `POST /v1/invoices/{id}/void` route, note editing/deletion, or server-synced truck stock (`device_books` remains alpha-gated).
- Offline queuing in iOS `FieldOutbox` for `estimates.create/revise/send`, `invoices.ensureCompletionDraft/updateLines`, and `jobs.progress(paused)` (backend `/v1/commands` already supports them; recommended as a dedicated follow-up batch).
