#!/bin/bash
# Read-only. Print a tag only for an untagged PR merge at the tip of main.
set -euo pipefail
cd "$(dirname "$0")/.."
repo=maccman/daybreak
commit=$(git rev-parse HEAD)
skip() { echo "$*" >&2; exit 0; }
main=$(gh api "repos/$repo/commits/main" --jq .sha)
[[ "$main" == "$commit" ]] || skip "Superseded by a newer push."
ci=$(gh api "repos/$repo/actions/workflows/ci.yml/runs?branch=main&event=push&head_sha=$commit&per_page=1" --jq '.workflow_runs[0].conclusion')
[[ "$ci" == success ]] || skip "The latest main CI run for $commit has not passed."
prs=$(gh api "repos/$repo/commits/$commit/pulls" --jq "
  .[] | select(.merged_at != null and .base.ref == \"main\" and
               .base.repo.full_name == \"$repo\" and .merge_commit_sha == \"$commit\") | .number")
[[ -n "$prs" ]] || skip "No PR merged at $commit."

# Reserve versions immediately, even while an earlier tag is still signing.
last=$(gh release view -R "$repo" --json tagName --jq .tagName)
info=$(./scripts/version.sh "$last")
build=${info##*=}
git merge-base --is-ancestor "$last" HEAD
tags=$(git tag --points-at HEAD --list 'v*')
while read -r tag; do
  if ./scripts/version.sh "$tag" >/dev/null 2>&1; then skip "$tag already points to $commit."; fi
done <<< "$tags"
tags=$(git tag --list --sort=-version:refname 'v*')
while read -r tag; do
  info=$(./scripts/version.sh "$tag" 2>/dev/null) || continue
  if (( ${info##*=} > build )); then build=${info##*=}; fi
  break
done <<< "$tags"

# The build number is the zero-based version index plus one.
(( build < 1000000000 )) || { echo 'Version range exhausted.' >&2; exit 1; }
printf 'tag=v%d.%d.%d\n' "$((build / 1000000))" "$((build / 1000 % 1000))" "$((build % 1000))"
