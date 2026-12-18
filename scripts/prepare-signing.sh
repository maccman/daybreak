#!/bin/bash
# Check the build on the clean signing Mac before importing the Apple identity.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${VERSION:?}" "${BUILD_NUMBER:?}"
[[ "$GITHUB_SHA" =~ ^[a-f0-9]{40}$ ]] || exit 2

# Allow only the standard in-bundle links for the two pinned frameworks.
/usr/bin/python3 -I - <<'PY'
from pathlib import PurePosixPath
from stat import S_ISLNK
from zipfile import ZipFile

base = "Rocket.app/Contents/Frameworks/Sparkle.framework/"
links = {base + name: "Versions/Current/" + name for name in (
    "Autoupdate", "Headers", "Modules", "PrivateHeaders", "Resources",
    "Sparkle", "Updater.app", "XPCServices")}
links[base + "Versions/Current"] = "B"
llama = "Rocket.app/Contents/Frameworks/llama.framework/"
links.update({llama + name: "Versions/Current/" + name for name in ("Headers", "Modules", "Resources", "llama")})
links[llama + "Versions/Current"] = "A"
with ZipFile("incoming/input.zip") as archive:
    for item in archive.infolist():
        path = PurePosixPath(item.filename)
        if (not item.filename.startswith("Rocket.app/") or ".." in path.parts
                or "\\" in item.filename or any(str(p) in links for p in path.parents)):
            raise SystemExit("Unexpected archive path")
        if S_ISLNK(item.external_attr >> 16) and archive.read(item).decode() != links.get(item.filename):
            raise SystemExit("Unexpected symbolic link")
PY

mkdir build
ditto -x -k incoming/input.zip build
app=build/Rocket.app
codesign --verify --strict --deep "$app"
plist="$app/Contents/Info.plist"
check() { test "$(plutil -extract "$1" raw "$plist")" = "$2" || { echo "Unexpected $1" >&2; exit 1; }; }
if [[ -n "${CI_BUILD_NUMBER:-}" ]]; then
  # CI ships a test app with updates off. Verify its identity before replacing
  # its plist with the release configuration from the tagged source.
  check CFBundleIdentifier app.rocket
  check CFBundleExecutable Rocket
  check RocketRepository maccman/rocket
  check CFBundleVersion "$CI_BUILD_NUMBER"
  ./scripts/write-info-plist.sh "$VERSION" "$BUILD_NUMBER"
fi
check CFBundleIdentifier app.rocket
check CFBundleExecutable Rocket
check CFBundleName Rocket
check CFBundleDisplayName Rocket
check RocketRepository maccman/rocket
check CFBundleShortVersionString "$VERSION"
check CFBundleVersion "$BUILD_NUMBER"
check SUFeedURL https://github.com/maccman/rocket/releases/latest/download/appcast.xml
check SUPublicEDKey "$(cat Resources/UpdatePublicKey.txt)"
for key in SURequireSignedFeed SURequireFeedBundleIdentifier SUVerifyUpdateBeforeExtraction; do
  check "$key" true
done
plutil -insert RocketSourceRevision -string "$GITHUB_SHA" "$plist"
