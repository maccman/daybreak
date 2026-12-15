#!/bin/bash
# Offline release rehearsal. No real GitHub writes, signing keys or inbox required.
set -euo pipefail
cd "$(dirname "$0")/.."
sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
mkdir "$sandbox"/{scripts,build,bin,uploaded}
cp scripts/{next-release,version,publish-assets,release}.sh "$sandbox/scripts/"
cd "$sandbox"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
git init -q -b main
git config user.name Fixture
git config user.email test@example.com
git commit --allow-empty -qm previous
git tag v0.8.0
git commit --allow-empty -qm merged
export PATH="$sandbox/bin:$PATH" RUNNER_TEMP="$sandbox"
export GITHUB_REPOSITORY=maccman/daybreak GITHUB_REF_NAME=v0.8.1 VERSION=0.8.1 BUILD_NUMBER=8002
GITHUB_SHA=$(git rev-parse HEAD)
export GITHUB_SHA
cat > bin/gh <<'GH'
#!/bin/bash
set -euo pipefail
case "$*" in
  "api repos/maccman/daybreak/commits/main "*) echo "${MAIN:-$GITHUB_SHA}" ;;
  "api repos/maccman/daybreak/actions/workflows/ci.yml/runs?branch=main&event=push&head_sha=$GITHUB_SHA&per_page=1 "*) echo "${RESULT:-success}" ;;
  "api repos/maccman/daybreak/commits/$GITHUB_SHA/pulls "*)
    printf '[{"merged_at":"2026-12-15","base":{"ref":"main","repo":{"full_name":"maccman/daybreak"}},"merge_commit_sha":"%s","number":7}]' "${MERGE:-$GITHUB_SHA}" | jq -r "$4" ;;
  "release view "*"--json tagName "*) echo "${LATEST:-v0.8.0}" ;;
  "release view v0.8.1") test -f "$RUNNER_TEMP/draft" ;;
  "release create v0.8.1 --draft --verify-tag --target $GITHUB_SHA "*) touch "$RUNNER_TEMP/draft" ;;
  "release view v0.8.1 --json isDraft,"*) printf 'true\t%s\tgithub-actions[bot]\n' "${TARGET:-$GITHUB_SHA}" ;;
  "release upload v0.8.1 "*)
    test -f "$RUNNER_TEMP/draft"
    shift 3
    for file in "$@"; do
      if [[ "$file" != --clobber ]]; then cp "$file" "$RUNNER_TEMP/uploaded/"; fi
    done ;;
  "release view v0.8.1 --json assets "*)
    cd "$RUNNER_TEMP/uploaded"
    shasum -a 256 ./* | awk '{print "sha256:" $1 "\t" substr($2,3)}'
    if [[ -n "${EXTRA:-}" ]]; then echo unexpected; fi ;;
  "release edit v0.8.1 --verify-tag --draft=false --latest") touch "$RUNNER_TEMP/published" ;;
  *) echo "Unexpected GitHub call: $*" >&2; exit 2 ;;
esac
GH
chmod +x bin/gh

test "$(./scripts/next-release.sh)" = tag=v0.8.1
expect_skip() {
  local plan
  plan=$(env "$@" ./scripts/next-release.sh)
  test -z "$plan"
}
expect_skip MAIN=older
expect_skip RESULT=failure
expect_skip MERGE=unrelated
git tag v0.8.1 HEAD^
git tag v1.0.0-beta HEAD^
test "$(./scripts/next-release.sh)" = tag=v0.8.2
git tag v0.8.999 HEAD^
test "$(./scripts/next-release.sh)" = tag=v0.9.0
git tag v0.999.999 HEAD^
test "$(./scripts/next-release.sh)" = tag=v1.0.0
git tag v1.0.0
expect_skip

# Official builds must never fall back to an ad hoc release.
cat > scripts/package-app.sh <<'SH'
#!/bin/bash
touch "$RUNNER_TEMP/packaged"
SH
chmod +x scripts/package-app.sh
if GITHUB_ACTIONS=true RUNNER_ENVIRONMENT=github-hosted UPDATE_REPOSITORY=maccman/daybreak \
  APPLE_TEAM_ID=1234567890 APPLE_SIGNING_IDENTITY='' ./scripts/release.sh 2>signing-error; then exit 1; fi
grep -q 'Expected the Daybreak Developer ID identity' signing-error
test ! -e packaged
touch build/Daybreak-0.8.1-macOS.{zip,dmg} build/{installation.md,appcast.xml,SHA256SUMS.txt}
if TARGET=wrong ./scripts/publish-assets.sh; then exit 1; fi
if EXTRA=1 ./scripts/publish-assets.sh > mismatch; then exit 1; fi
grep -q '^+unexpected' mismatch
if LATEST=v0.9.0 ./scripts/publish-assets.sh; then exit 1; fi
test ! -e published
echo "New build" > build/Daybreak-0.8.1-macOS.zip
./scripts/publish-assets.sh
cmp build/Daybreak-0.8.1-macOS.zip uploaded/Daybreak-0.8.1-macOS.zip
test -f published
echo "Release checks passed."
