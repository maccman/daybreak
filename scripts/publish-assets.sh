#!/bin/bash
# Only publish a draft containing the exact files verified on this runner.
set -euo pipefail
cd "$(dirname "$0")/.."
tag="${GITHUB_REF_NAME:?}"
test "$tag" = "v${VERSION:?}"
if [[ "$GITHUB_REPOSITORY" == maccman/daybreak ]]; then
  latest=$(gh release view --json tagName --jq .tagName)
  previous=$(./scripts/version.sh "$latest")
  (( BUILD_NUMBER > ${previous##*=} )) || { echo "Already published $latest or newer." >&2; exit 1; }
fi
if ! gh release view "$tag" >/dev/null 2>&1; then
  gh release create "$tag" --draft --verify-tag --target "$GITHUB_SHA" --title "Daybreak $VERSION" \
    --generate-notes --notes-file build/installation.md
fi
draft=$(gh release view "$tag" --json isDraft,targetCommitish,author --jq '[.isDraft, .targetCommitish, .author.login] | @tsv')
test "$draft" = "$(printf 'true\t%s\tgithub-actions[bot]' "$GITHUB_SHA")" || {
  echo "Expected a workflow draft for $GITHUB_SHA. Inspect $tag before retrying." >&2
  exit 1
}
assets=("Daybreak-$VERSION-macOS.zip" "Daybreak-$VERSION-macOS.dmg" appcast.xml SHA256SUMS.txt)
cd build
gh release upload "$tag" "${assets[@]}" --clobber
gh release view "$tag" --json assets --jq '.assets[] | [.digest, .name] | @tsv' | LC_ALL=C sort > "$RUNNER_TEMP/remote"
shasum -a 256 "${assets[@]}" | awk '{print "sha256:" $1 "\t" $2}' | LC_ALL=C sort > "$RUNNER_TEMP/local"
diff -u "$RUNNER_TEMP/local" "$RUNNER_TEMP/remote"
gh release edit "$tag" --verify-tag --draft=false --latest
