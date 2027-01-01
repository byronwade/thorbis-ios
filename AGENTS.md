# Native iOS app (SwiftUI)

This repository is the native SwiftUI field app built from the Paper "Thorbis Mobile" page
(file "Thorbis — Schedule Redesign", page B-0, 390×844 artboards). It is a thin client of the
canonical API, which lives in the `byronwade/Thorbis-TanStack` repository (`services/api`; routes
in `services/api/src/routes/manifest.ts`, OpenAPI in `services/api/openapi.json`). No business
rules live here.

- Generate the project with `xcodegen` (the `.xcodeproj` is not committed).
- Apple commerce rules from `contracts/mobile/mobile.md` and ADR-0018 in
  `Thorbis-TanStack` apply: no plan purchase, upgrade, pricing, StoreKit/IAP or external checkout
  surfaces, and no arbitrary URL opening.
- Auth: the Better Auth session cookie (`/api/auth/sign-in/email`). A release build talks only to
  `https://app.thorbis.com`. A debug build can be pointed at an API on a loopback address with
  `THORBIS_API_URL`; nothing else is accepted.
- Remote CI (`.github/workflows/*`, `.depot/`, Dependabot) is permanently retired. Verify changes
  locally on a Mac (`xcodegen`, `xcodebuild test`, plus `python3 -m unittest` on `scripts/tests/`,
  `scripts/hidden_characters.py --check`, `scripts/ios_routes.py --check`,
  `scripts/release_notes.py --check`, and `scripts/lint-stock-controls.sh`). TestFlight builds run
  locally on a Mac with `scripts/testflight.sh`; README.md has the steps.

## App-wide golden rules — required for every change

Read [docs/design/ios-golden-rules.md](docs/design/ios-golden-rules.md) and follow
[docs/design/ios-implementation-process.md](docs/design/ios-implementation-process.md)
before changing any iOS feature, screen, shared component or workflow. The complete
user-supplied field-management guidelines are preserved at
[docs/design/references/ios-field-management-guidelines-source.md](docs/design/references/ios-field-management-guidelines-source.md).
Apply this context to work already in progress as well as future work.

- Thorbis owns operational hierarchy, Paper owns referenced layouts, Apple owns
  native system behavior, and Linear supplies interaction grammar. Reuse shared
  components; keep the app clean and consistent without removing features.
- Place/problem first, one obvious next action, native navigation, progressive
  disclosure, accessible text/targets and truthful saved/offline/pending states.
- Preserve canonical tenant/capability/job/document/revision/idempotency authority.
  Customer mode shows only its job, with clear prices, discounts and payments.
- Treat research examples and unverified platform claims as guidance, not shipped
  behavior or new API contracts. Never imply a feature or release is ready without
  matching evidence. Keep remaining gaps and unfinished work explicit.

## What's new notes (every update)

People see a What's new sheet once after each update (design.thorbis.com MA-19..MA-22). Each note
is one file in `Thorbis/Resources/ReleaseNotes`.

- Every PR that changes what people see adds one new file there, named after its unique id:
  `yyyy-MM-dd-short-name.json`, with `id`, today's `date`, `highlights` (`symbol`, `title`,
  `detail`) and `fixes`. Copy the newest file as a start. Edit no list and no other note, so two
  PRs never collide. The entries in `Thorbis/Sources/ReleaseNotes.swift` are the closed archive.
  Unshipped notes fold into one sheet.
- Write what the person can now do, in domain words: title at most 40 characters, one sentence
  at most 110, at most five highlights; count anything smaller in `fixes`. No ticket ids, code
  names, batch numbers or "bug fixes and improvements".
- Before uploading a TestFlight build, check that every user-visible change since the last build
  has a note; add a catch-up note if one is missing. `python3 scripts/release_notes.py --check`
  (on any computer) and `WhatsNewTests` enforce the rules.
- Preview the sheet with `--paper-preview --paper-preview-screen whats-new`.
