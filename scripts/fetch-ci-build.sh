#!/bin/bash
# Only accept an artifact from the successful main push for the tagged commit.
# Print its CI build number, or nothing when a source rebuild is necessary.
set -euo pipefail
cd "$(dirname "$0")/.."
repo=maccman/daybreak
[[ "$GITHUB_REPOSITORY" == "$repo" && "$GITHUB_SHA" =~ ^[a-f0-9]{40}$ ]] || exit 2
fail() { echo "$*" >&2; exit 1; }
rebuild() { echo "$* Rebuilding from the tag." >&2; exit 0; }

runs=$(gh api "repos/$repo/actions/workflows/ci.yml/runs?branch=main&event=push&head_sha=$GITHUB_SHA&per_page=1")
ci=$(jq -er --arg repo "$repo" --arg sha "$GITHUB_SHA" '
  .workflow_runs[0] | select(.path == ".github/workflows/ci.yml" and
    .head_repository.full_name == $repo and .head_sha == $sha and
    .event == "push" and .head_branch == "main" and .conclusion == "success") |
  [.id, .run_number, .run_attempt] | @tsv' <<< "$runs") || fail "Expected passing main CI for $GITHUB_SHA."
read -r run number attempt <<< "$ci"
[[ "$run" =~ ^[0-9]+$ && "$number" =~ ^[0-9]+$ ]] || exit 1
# GitHub lists artifacts by run, not attempt. Don't pick up a failed attempt's files.
[[ "$attempt" == 1 ]] || rebuild "Main CI was rerun."

lookup_build() {
  artifacts=$(gh api "repos/$repo/actions/runs/$run/artifacts?name=Daybreak-macOS-$GITHUB_SHA")
  if jq -e '.total_count == 0 or (.total_count == 1 and .artifacts[0].expired == true)' <<< "$artifacts" >/dev/null; then
    rebuild "The main build is no longer available."
  fi
}
lookup_build
artifact=$(jq -er --arg sha "$GITHUB_SHA" --argjson run "$run" '
  select(.total_count == 1) | .artifacts[0] |
  select(.name == "Daybreak-macOS-" + $sha and .expired == false and
    .workflow_run.id == $run and .workflow_run.head_branch == "main" and .workflow_run.head_sha == $sha) |
  [.id, .digest] | @tsv' <<< "$artifacts") || fail "Unexpected CI artifact for run $run."
read -r id digest <<< "$artifact"
[[ "$id" =~ ^[0-9]+$ && "$digest" =~ ^sha256:[a-f0-9]{64}$ ]] || fail "Missing artifact ID or SHA-256."

mkdir build
if ! gh api "repos/$repo/actions/artifacts/$id/zip" > build/ci.zip; then
  # It may have expired since the lookup. Only rebuild if GitHub confirms it.
  lookup_build
  fail "Could not download CI artifact $id."
fi
actual=$(shasum -a 256 build/ci.zip)
[[ "sha256:${actual%% *}" == "$digest" ]] || fail "CI artifact digest mismatch."
unzip -p build/ci.zip 'Daybreak-*-macOS.zip' > build/input.zip
expected=$(unzip -p build/ci.zip SHA256SUMS.txt)
actual=$(shasum -a 256 build/input.zip)
[[ "${actual%% *}" == "${expected%% *}" ]] || fail "App archive digest mismatch."
echo "$number"
