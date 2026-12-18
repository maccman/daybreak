#!/bin/bash
# Accept only the expected Apple team, official update settings and exact tagged source.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${APPLE_TEAM_ID:?Missing release environment variable}" "${VERSION:?}" "${BUILD_NUMBER:?}" "${GITHUB_SHA:?}"
[[ "$APPLE_TEAM_ID" =~ ^[A-Z0-9]{10}$ && "$GITHUB_SHA" =~ ^[0-9a-f]{40}$ && "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 2
stem="build/Rocket-$VERSION-macOS"
work=$(mktemp -d)
mounted=false
cleanup() {
  if [[ "$mounted" == true ]]; then hdiutil detach "$work/disk" || return; fi
  rm -rf "$work"
}
trap cleanup EXIT
requirement="anchor apple generic and certificate leaf[subject.OU] = \"$APPLE_TEAM_ID\" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
verify() {
  codesign --verify --strict --deep -R="$requirement and identifier \"$2\"" "$1"
  xcrun stapler validate "$1"
}
verify "$stem.dmg" app.rocket.dmg
hdiutil verify "$stem.dmg"
mkdir "$work/disk"
hdiutil attach -readonly -nobrowse -mountpoint "$work/disk" "$stem.dmg"
mounted=true
ditto -x -k "$stem.zip" "$work/archive"
for app in "$work/disk/Rocket.app" "$work/archive/Rocket.app"; do
  [[ -d "$app" && ! -L "$app" ]]
  verify "$app" app.rocket
  plist="$app/Contents/Info.plist"
  check() { test "$(plutil -extract "$1" raw "$plist")" = "$2" || { echo "Unexpected $1" >&2; exit 1; }; }
  check CFBundleIdentifier app.rocket
  check CFBundleExecutable Rocket
  check CFBundleVersion "$BUILD_NUMBER"
  check CFBundleName Rocket
  check CFBundleDisplayName Rocket
  check RocketRepository maccman/rocket
  check CFBundleShortVersionString "$VERSION"
  check RocketSourceRevision "$GITHUB_SHA"
  check SUFeedURL https://github.com/maccman/rocket/releases/latest/download/appcast.xml
  check SUPublicEDKey "$(cat Resources/UpdatePublicKey.txt)"
  for key in SURequireSignedFeed SURequireFeedBundleIdentifier SUVerifyUpdateBeforeExtraction; do
    check "$key" true
  done
done
cmp "$work/disk/Rocket.app/Contents/MacOS/Rocket" "$work/archive/Rocket.app/Contents/MacOS/Rocket"
echo "Verified both notarized packages for $GITHUB_SHA"
