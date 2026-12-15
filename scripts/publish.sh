#!/bin/bash
# Maintainer command. The local GitHub CLI bridges two repos with no shared token.
set -euo pipefail
cd "$(dirname "$0")/.."
tag="${1:?Usage: ./scripts/publish.sh vX.Y.Z [successful-signing-run-id]}"
version_info=$(./scripts/version.sh "$tag")
version="${tag#v}"
repo=maccman/daybreak
signer=maccman/cue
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
ref=$(gh api "repos/$repo/git/matching-refs/tags/$tag" --jq ".[] | select(.ref == \"refs/tags/$tag\") | .object.sha")
[[ -z "$ref" || "$ref" == "$commit" ]] || { echo 'Tag points at another commit.' >&2; exit 1; }
run=${2:-}
if [[ -z "$run" ]]; then
  ci=$(gh api "repos/$repo/actions/workflows/ci.yml/runs?branch=main&head_sha=$commit&event=push&per_page=1" --jq '.workflow_runs[0].conclusion')
  test "$ci" = success || { echo 'Wait for main CI to pass before publishing.' >&2; exit 1; }
  run=$(gh api --method POST "repos/$signer/actions/workflows/sign-daybreak.yml/dispatches" \
    -f ref=main -f "inputs[tag]=$tag" -f "inputs[revision]=$commit" -F return_run_details=true --jq .workflow_run_id)
fi
[[ "$run" =~ ^[0-9]+$ ]] || { echo 'Expected a signing workflow run ID.' >&2; exit 1; }
echo "Signing https://github.com/$signer/actions/runs/$run"
echo "Resume before staging with ./scripts/publish.sh $tag $run"
# GitHub can return the dispatch ID before the watch endpoint sees the run.
# Retry only the lookup. A second dispatch would start another signing job.
for delay in 1 2 4 8 16; do
  if gh api "repos/$signer/actions/runs/$run?exclude_pull_requests=true" --silent 2>/dev/null; then break; fi
  sleep "$delay"
done
gh run watch "$run" -R "$signer" --interval 12 --exit-status
valid=$(gh api "repos/$signer/actions/runs/$run" --jq '
  .path == ".github/workflows/sign-daybreak.yml" and .head_branch == "main" and
  .event == "workflow_dispatch" and .actor.id == 2142 and .triggering_actor.id == 2142 and
  .conclusion == "success"')
test "$valid" = true
artifacts=$(mktemp -d)
trap 'rm -rf "$artifacts"' EXIT
gh run download "$run" -R "$signer" --name "Daybreak-$tag-$commit" --dir "$artifacts"
stem="Daybreak-$version-macOS"
for extension in dmg zip; do
  file="$artifacts/$stem.$extension"
  [[ -f "$file" && ! -L "$file" && -s "$file" ]]
done
gh release create "$tag" -R "$repo" --draft --target "$commit" --title "Daybreak $version" \
  --generate-notes --notes "Signed with Developer ID and notarized by Apple. For Apple Silicon on macOS 26 or later. Open the DMG and drag Daybreak into Applications." \
  "$artifacts/$stem.zip" "$artifacts/$stem.dmg"
# Pushing a protected tag starts the normal Daybreak release workflow.
if [[ -z "$ref" ]]; then
  gh api --method POST "repos/$repo/git/refs" -f "ref=refs/tags/$tag" -f "sha=$commit" --silent
else
  gh workflow run release.yml -R "$repo" --ref "$tag"
fi
echo "Follow publication at https://github.com/$repo/actions/workflows/release.yml"
