#!/usr/bin/env bash
# Store a folder of pictures as one archive in the repository's object store, and name it in a commit
# status so `scripts/fetch-screens.sh` can find it. No branch or tag is written.
set -euo pipefail

pictures=${1:?folder of pictures}
commit=${2:?commit}
look=${3:?light or dark}
repository=${GITHUB_REPOSITORY:?}

manifest="$pictures/.captured-$look"
[[ -s "$manifest" ]] || { echo "No complete $look capture to share" >&2; exit 1; }
files=()
while IFS= read -r name; do
  [[ -s "$pictures/$look/$name" ]] || { echo "Missing picture: $look/$name" >&2; exit 1; }
  files+=("$look/$name")
done <"$manifest"
work=$(mktemp -d)
tar -czf "$work/screens.tgz" -C "$pictures" "${files[@]}"
base64 -i "$work/screens.tgz" | tr -d '\n' | jq -Rs '{encoding: "base64", content: .}' >"$work/blob.json"
blob=$(gh api "repos/$repository/git/blobs" --input "$work/blob.json" --jq .sha)
count=${#files[@]}
gh api "repos/$repository/statuses/$commit" -f state=success -f context="screens ($look)" \
  -f description="$count pictures in blob $blob" --silent
echo "$count $look pictures in blob $blob"
