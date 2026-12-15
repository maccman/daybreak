#!/bin/bash
# Manual override for an explicit version. The tag starts Daybreak's release workflow.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $# == 1 ]] || { echo 'Usage: ./scripts/publish.sh vX.Y.Z' >&2; exit 2; }
tag=$1
version_info=$(./scripts/version.sh "$tag")
repo=maccman/daybreak
commit=$(git rev-parse HEAD)
test -z "$(git status --porcelain)" || { echo 'Use a clean checkout.' >&2; exit 1; }
test "$(gh api user --jq .id)" = 2142 || { echo 'Only the repository owner can request signing.' >&2; exit 1; }
test "$(gh api "repos/$repo/commits/main" --jq .sha)" = "$commit" || { echo 'Check out the latest main commit.' >&2; exit 1; }
last=$(gh release view -R "$repo" --json tagName --jq .tagName)
previous=$(./scripts/version.sh "$last")
(( ${version_info##*=} > ${previous##*=} )) || { echo "Choose a newer version than $last." >&2; exit 1; }
if gh release view "$tag" -R "$repo" >/dev/null 2>&1; then
  echo "$tag already has a release or draft. Inspect it before retrying." >&2
  exit 1
fi
ci=$(gh api "repos/$repo/actions/workflows/ci.yml/runs?branch=main&head_sha=$commit&event=push&per_page=1" --jq '.workflow_runs[0].conclusion')
test "$ci" = success || { echo 'Wait for main CI to pass before publishing.' >&2; exit 1; }
gh api --method POST "repos/$repo/git/refs" -f "ref=refs/tags/$tag" -f "sha=$commit" --silent
echo "Follow publication at https://github.com/$repo/actions/workflows/release.yml"
