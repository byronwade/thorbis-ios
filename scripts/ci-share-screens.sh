#!/usr/bin/env bash
# Store a folder of pictures as one archive in the repository's object store, and name it in a commit
# status so `scripts/fetch-screens.sh` can find it. No branch or tag is written.
set -euo pipefail

pictures=${1:?folder of pictures}
commit=${2:?commit}
look=${3:?light or dark}
repository=${GITHUB_REPOSITORY:?}

[[ -d "$pictures/$look" ]] || { echo "No $look pictures to share"; exit 0; }
work=$(mktemp -d)
tar -czf "$work/screens.tgz" -C "$pictures" "$look"
base64 -i "$work/screens.tgz" | tr -d '\n' | jq -Rs '{encoding: "base64", content: .}' >"$work/blob.json"
blob=$(gh api "repos/$repository/git/blobs" --input "$work/blob.json" --jq .sha)
count=$(find "$pictures/$look" -name '*.jpg' | wc -l | tr -d ' ')
gh api "repos/$repository/statuses/$commit" -f state=success -f context="screens ($look)" \
  -f description="$count pictures in blob $blob" --silent
echo "$count $look pictures in blob $blob"
