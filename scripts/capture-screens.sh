#!/usr/bin/env bash
# Photograph the app's screens on a booted simulator, from the design preview's sample data.
#
#   scripts/capture-screens.sh <simulator id> <output folder> [light|dark|both] [screen ...]
#
# The screens come from scripts/design-screens.txt unless some are named. Each one is a fresh launch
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

case "$appearance" in
  both) looks=(light dark) ;;
  light | dark) looks=("$appearance") ;;
  *) echo "appearance is light, dark or both" >&2; exit 2 ;;
esac

lines=()
if (( $# )); then
  lines=("$@")
else
  while IFS= read -r line; do
    line=${line%%#*}
    [[ -n "${line// /}" ]] && lines+=("$line")
  done <"$here/design-screens.txt"
fi

xcrun simctl status_bar "$simulator_id" override --time 9:41 --batteryState charged --batteryLevel 100 \
  --wifiBars 3 --cellularBars 4 || true

missed=()
for look in "${looks[@]}"; do
  mkdir -p "$output/$look"
  xcrun simctl ui "$simulator_id" appearance "$look"
  for line in "${lines[@]}"; do
    read -r -a parts <<<"$line"
    name=${parts[0]}
    screen=${name%%+*}
    bounded 20 xcrun simctl terminate "$simulator_id" "$bundle" >/dev/null 2>&1 || true
    if ! bounded 60 xcrun simctl launch "$simulator_id" "$bundle" --paper-preview \
      --paper-preview-screen "$screen" ${parts[@]+"${parts[@]:1}"} >/dev/null 2>&1; then
      missed+=("$look/$name")
      continue
    fi
    sleep "$settle"
    shot="$output/$look/$name.png"
    if bounded 30 xcrun simctl io "$simulator_id" screenshot "$shot" >/dev/null 2>&1; then
      width=$(sips -g pixelWidth "$shot" | awk '/pixelWidth/ { print $2 }')
      sips -s format jpeg -s formatOptions 82 --resampleWidth $((width / 2)) "$shot" \
        --out "${shot%.png}.jpg" >/dev/null
      rm -f "$shot"
    else
      missed+=("$look/$name")
    fi
  done
done
bounded 20 xcrun simctl terminate "$simulator_id" "$bundle" >/dev/null 2>&1 || true

echo "Captured $(find "$output" -name '*.jpg' | wc -l | tr -d ' ') pictures"
if (( ${#missed[@]} )); then
  printf 'Not captured: %s\n' "${missed[@]}"
fi
