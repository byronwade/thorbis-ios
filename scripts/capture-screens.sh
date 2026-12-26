#!/usr/bin/env bash
# Photograph the app's screens on a booted simulator, from the design preview's sample data.
#
#   scripts/capture-screens.sh <simulator id> <output folder> [light|dark|both] [screen ...]
#
# The screens and their arguments come from scripts/design-screens.txt. Each one is a fresh launch
# (`--paper-preview --paper-preview-screen <name>`), so no screen inherits another's state. A line in
# the file may carry more launch arguments after the name; `name+suffix` names the picture apart from
# the screen it opens. Pictures are JPEG, half the device's pixels wide: small enough to keep.
set -euo pipefail

simulator_id=${1:?simulator id}
output=${2:?output folder}
appearance=${3:-both}
shift $(( $# > 3 ? 3 : $# ))
bundle=com.thorbis.field
settle=${THORBIS_SCREEN_SETTLE:-3.5}
here=$(cd "$(dirname "$0")" && pwd)

# Nothing else bounds a simctl call that hangs.
bounded() { perl -e 'alarm shift; exec @ARGV' "$@"; }

# Some previews open a sheet only after a job or document has loaded. A fixed
# launch delay can then produce a valid picture of the page underneath.
sheet_depth() {
  case "$1" in
    builder-picker | builder-text | invoice-payment | invoice-payment-refund | invoice-payment-refund-form) echo 2 ;;
    jobs-filters | job+edit | job-assign | job-add | job-voice-note | job-checklist | job-reschedule | \
    job-cant-start | job-running-late | new-job | book-job* | new-customer | new-estimate | estimate-draft | \
    estimate-revision | builder-options | builder-line | invoice-detail* | invoice-editor | invoice-editor-line | \
    export-report | signature | settings | whats-new) echo 1 ;;
    *) echo 0 ;;
  esac
}

wait_for_sheet() {
  local ticket=$1 data marker attempt
  data=$(bounded 10 xcrun simctl get_app_container "$simulator_id" "$bundle" data) || return 1
  [[ "$data" == /* ]] || return 1
  marker="$data/tmp/thorbis-sheet-ready"
  for ((attempt=0; attempt<75; attempt++)); do
    if [[ -r "$marker" && "$(<"$marker")" == "$ticket" ]]; then return 0; fi
    sleep 0.2
  done
  return 1
}

case "$appearance" in
  both) looks=(light dark) ;;
  light | dark) looks=("$appearance") ;;
  *) echo "appearance is light, dark or both" >&2; exit 2 ;;
esac

mkdir -p "$output"
# Invalidate a previous run before doing anything that can fail. Only a complete set may be shared.
for look in "${looks[@]}"; do
  : > "$output/.captured-$look"
done

manifest=()
while IFS= read -r line || [[ -n "$line" ]]; do
  line=${line%%#*}
  [[ "$line" =~ [^[:space:]] ]] && manifest+=("$line")
done <"$here/design-screens.txt"
(( ${#manifest[@]} )) || { echo "No screens in design-screens.txt" >&2; exit 2; }

lines=()
if (( $# )); then
  for name in "$@"; do
    found=false
    for line in "${manifest[@]}"; do
      read -r key _ <<<"$line"
      if [[ "$key" == "$name" ]]; then
        lines+=("$line")
        found=true
        break
      fi
    done
    if [[ "$found" != true ]]; then echo "Unknown screen: $name" >&2; exit 2; fi
  done
else
  lines=("${manifest[@]}")
fi

bounded 20 xcrun simctl status_bar "$simulator_id" override --time 9:41 --batteryState charged --batteryLevel 100 \
  --wifiBars 3 --cellularBars 4 || true

missed=()
for look in "${looks[@]}"; do
  mkdir -p "$output/$look"
  bounded 20 xcrun simctl ui "$simulator_id" appearance "$look"
  for line in "${lines[@]}"; do
    read -r -a parts <<<"$line"
    name=${parts[0]}
    screen=${name%%+*}
    depth=$(sheet_depth "$name")
    ticket=""
    if (( depth )); then ticket="$depth-$$-$RANDOM-$RANDOM"; fi
    bounded 20 xcrun simctl terminate "$simulator_id" "$bundle" >/dev/null 2>&1 || true
    if ! SIMCTL_CHILD_THORBIS_PREVIEW_SHEET="$ticket" bounded 60 xcrun simctl launch "$simulator_id" "$bundle" --paper-preview \
      --paper-preview-screen "$screen" ${parts[@]+"${parts[@]:1}"} >/dev/null 2>&1; then
      missed+=("$look/$name")
      continue
    fi
    sleep "$settle"
    if [[ -n "$ticket" ]] && ! wait_for_sheet "$ticket"; then
      echo "Sheet did not open for $look/$name" >&2
      missed+=("$look/$name")
      continue
    fi
    shot="$output/$look/$name.png"
    if bounded 30 xcrun simctl io "$simulator_id" screenshot "$shot" >/dev/null 2>&1; then
      width=$(sips -g pixelWidth "$shot" | awk '/pixelWidth/ { print $2 }')
      sips -s format jpeg -s formatOptions 82 --resampleWidth $((width / 2)) "$shot" \
        --out "${shot%.png}.jpg" >/dev/null
      [[ -s "${shot%.png}.jpg" ]] || missed+=("$look/$name")
      rm -f "$shot"
    else
      missed+=("$look/$name")
    fi
  done
done
bounded 20 xcrun simctl terminate "$simulator_id" "$bundle" >/dev/null 2>&1 || true

echo "Captured $(find "$output" -name '*.jpg' | wc -l | tr -d ' ') pictures"
if (( ${#missed[@]} )); then
  printf 'Not captured: %s\n' "${missed[@]}" >&2
  exit 1
fi
for look in "${looks[@]}"; do
  printf '%s\n' "${lines[@]}" | awk '{print $1 ".jpg"}' > "$output/.captured-$look"
done
