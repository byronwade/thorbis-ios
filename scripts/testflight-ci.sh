#!/usr/bin/env bash
# The two halves of a TestFlight build on a GitHub Mac (.github/workflows/testflight.yml). Apple
# signs it in its cloud with an App Store Connect API key, so no certificate or profile is stored
# anywhere. On a Mac signed in to Xcode, use scripts/testflight.sh.
#
#   scripts/testflight-ci.sh archive <build number> <folder>  # needs no key
#   scripts/testflight-ci.sh upload <build number> <folder>   # sign, check, upload; --no-upload stops before it
#
# Apart on purpose, and on two Macs: the first half runs the build tools and packages of other people,
# which could read a key or change a script on the machine they run on. The second runs only this
# repository's scripts and Apple's tools.
set -euo pipefail

cd "$(dirname "$0")/.."
half="${1:-}" build_number="${2:-}" root="${3:-}"
[[ "$build_number" =~ ^[1-9][0-9]*$ && -n "$root" ]] || { sed -n '6,7p' "$0" >&2; exit 2; }
archive="$root/Thorbis.xcarchive"

make_archive() {
  local app="$archive/Products/Applications/Thorbis.app" code
  xcodegen generate
  # Unsigned: automatic signing would ask Apple for a new development certificate on every new
  # machine, and an account may hold only a few.
  xcodebuild -project Thorbis.xcodeproj -scheme Thorbis -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$root/derived" \
    -clonedSourcePackagesDirPath "${THORBIS_SPM_CACHE:-$root/packages}" \
    -archivePath "$archive" CURRENT_PROJECT_VERSION="$build_number" CODE_SIGNING_ALLOWED=NO archive
  # Export signs with the entitlements it finds in the archive's own signature, and an unsigned
  # archive has none. So sign it here with no identity, inside out, to write them in.
  for code in "$app"/Frameworks/*; do
    if [[ -e "$code" ]]; then codesign --force --sign - "$code"; fi
  done
  codesign --force --sign - --entitlements ThorbisWidgets/ThorbisWidgets.entitlements "$app/PlugIns/ThorbisWidgets.appex"
  codesign --force --sign - --entitlements Thorbis/Resources/Thorbis.entitlements "$app"
  python3 scripts/audit_tap_to_pay_build.py "$app"
}

sign_and_upload() {
  : "${ASC_KEY_ID:?is not set}" "${ASC_ISSUER_ID:?is not set}" "${ASC_KEY_P8:?is not set}"
  local ipa="$root/export/Thorbis.ipa" app_id result
  # altool finds a key by this name, in the folder API_PRIVATE_KEYS_DIR names.
  keys="$(mktemp -d "$root/keys.XXXXXX")"
  trap 'rm -rf "$keys"' EXIT
  (umask 077 && printf '%s\n' "$ASC_KEY_P8" > "$keys/AuthKey_$ASC_KEY_ID.p8")

  # Export to a file, never straight to Apple: what is checked below is what is uploaded. Keep the
  # number chosen for this build; Xcode would otherwise renumber it.
  python3 - docs/release/ExportOptions.plist "$root/ExportOptions.plist" <<'PY'
import plistlib, sys
with open(sys.argv[1], "rb") as source:
    options = plistlib.load(source)
options.update(destination="export", manageAppVersionAndBuildNumber=False)
with open(sys.argv[2], "wb") as target:
    plistlib.dump(options, target)
PY
  xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$root/ExportOptions.plist" \
    -exportPath "$root/export" -allowProvisioningUpdates \
    -authenticationKeyPath "$keys/AuthKey_$ASC_KEY_ID.p8" -authenticationKeyID "$ASC_KEY_ID" \
    -authenticationKeyIssuerID "$ASC_ISSUER_ID"
  unzip -q "$ipa" -d "$root/audit"
  python3 scripts/audit_release_entitlements.py "$root/audit/Payload/Thorbis.app"
  python3 scripts/audit_tap_to_pay_build.py "$root/audit/Payload/Thorbis.app" --distribution

  if [[ "${1:-}" == "--no-upload" ]]; then
    result="Build $build_number was made, signed and checked. It was not uploaded."
  else
    # --apple-id is the app's number, not an account. Without it Xcode 26 can pick another app whose
    # id starts the same (developer.apple.com/forums/thread/803105).
    app_id=$(python3 scripts/app_store_connect.py app-id)
    API_PRIVATE_KEYS_DIR="$keys" xcrun altool --upload-app -f "$ipa" -t ios --apple-id "$app_id" \
      --apiKey "$ASC_KEY_ID" --apiIssuer "$ASC_ISSUER_ID"
    # Uploads have been reported as done and never arrived (thread 799015 there), so ask Apple.
    python3 scripts/app_store_connect.py wait-build "$build_number"
    result="Build $build_number is in App Store Connect. Apple takes a few minutes to process it."
  fi
  echo "$result"
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then echo "$result" >> "$GITHUB_STEP_SUMMARY"; fi
}

case "$half" in
  archive) mkdir -p "$root"; make_archive ;;
  upload) sign_and_upload "${4:-}" ;;
  *) echo "Say archive or upload" >&2; exit 2 ;;
esac
