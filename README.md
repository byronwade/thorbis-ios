# Thorbis iOS (SwiftUI)

Native field app for technicians, owners and office staff: schedule, jobs and the job screen,
customers, estimates, invoices and payments, messages, search, reports, team and settings.
Design source: Paper → "Thorbis Mobile".

The app is a client of the Thorbis API, which lives in the `byronwade/Thorbis-TanStack`
repository (`services/api`). No business rules live here.

All iOS work follows the [app-wide golden rules](docs/design/ios-golden-rules.md)
and [implementation/review process](docs/design/ios-implementation-process.md).
The full user-supplied field-management design guidelines are retained as context;
existing implementation gaps remain explicit in [design coverage](docs/design/README.md).

```sh
xcodegen generate
xcodebuild -project Thorbis.xcodeproj -scheme Thorbis -sdk iphonesimulator \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro' -derivedDataPath build build
```

A release build talks only to `https://app.thorbis.com`. A debug build can be pointed at an API
running on this Mac: set `THORBIS_API_URL` in the scheme's environment to a loopback address such
as `http://localhost:8799` (where `pnpm dev` serves it), then sign in with an account on that
API. Running the API locally is covered by `docs/runbooks/local-development.md` in
`Thorbis-TanStack`.

## TestFlight

On a Mac signed in to Xcode with team T677262U5B, pick the next build number after the latest one
in App Store Connect and run:

```sh
BUILD_NUMBER=<n> scripts/testflight.sh             # test, archive, upload
BUILD_NUMBER=<n> scripts/testflight.sh --no-upload # stop after exporting the .ipa
```

Record each upload in `docs/release/build-<n>.md`.

## Local verification

Remote CI (`.github/workflows/*`, `.depot/`, Dependabot, and other hosted CI configs) is
permanently retired; `scripts/tests/test_no_ci.py` fails if any banned CI config path returns.
Verify changes locally before pushing or merging:

```sh
# App build and tests (macOS + Xcode)
xcodegen generate
xcodebuild -project Thorbis.xcodeproj -scheme Thorbis -sdk iphonesimulator \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro' -derivedDataPath build test

# Repository checks (any Unix machine with Python 3 and bash)
python3 scripts/hidden_characters.py --check
python3 scripts/ios_routes.py --check
python3 scripts/release_notes.py --check
bash scripts/lint-stock-controls.sh
python3 -m unittest -v \
  scripts/tests/test_no_ci.py \
  scripts/tests/test_hidden_characters.py \
  scripts/tests/test_ios_routes.py \
  scripts/tests/test_release_notes.py \
  scripts/tests/test_stock_control_guard.py \
  scripts/tests/test_tap_to_pay_build_audit.py \
  scripts/tests/test_capture_screens.py
```

Additional local-Mac tools:
- `scripts/testflight.sh` archives, audits, and uploads TestFlight builds (`scripts/tests/test_testflight_upload.py` exercises it on macOS).
- `scripts/capture-screens.sh` captures preview screenshots from `scripts/design-screens.txt` on a booted simulator.
- `scripts/tests/*_host.py` compile and exercise small Swift slices directly with `swiftc` on macOS.
- `scripts/ios_routes.py --refresh <web checkout>` refreshes the pinned route catalog (`scripts/ios-endpoints.json`) from `Thorbis-TanStack` `origin/main` when new endpoints ship.
- `scripts/hidden_characters.py --check` scans tracked `.swift`, `.py`, and `.sh` files for raw invisible, bidi, or format characters.
