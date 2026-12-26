#!/usr/bin/env bash
# Bring back the pictures the "iOS screens" workflow took of a commit.
#
#   scripts/fetch-screens.sh <commit> <output folder>
set -euo pipefail

commit=${1:?commit}
output=${2:?output folder}
repository=${GITHUB_REPOSITORY:-byronwade/thorbis-ios}

mkdir -p "$output"
gh api "repos/$repository/commits/$commit/status" \
  --jq '.statuses[] | select(.state == "success" and (.context | startswith("screens ("))) | .description | split(" ") | last' |
  while read -r blob; do
    gh api "repos/$repository/git/blobs/$blob" -H 'Accept: application/vnd.github.raw+json' |
      tar -xzf - -C "$output"
  done
find "$output" -name '*.jpg' | wc -l
