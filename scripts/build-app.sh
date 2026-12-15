#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
export SDKROOT
config=release
if [[ $# -gt 0 && ( "$1" == debug || "$1" == release ) ]]; then config=$1; shift; fi
version=0.8.0
build=1
zip=0
dmg=0
sums=0
preview=0
while [[ $# -gt 0 ]]; do
  case $1 in
    --version) version=$2; shift;;
    --build-number) build=$2; shift;;
    --preview) preview=1;;
    --zip) zip=1;;
    --dmg) dmg=1;;
    --checksums) sums=1;;
    *) echo "Unknown option: $1" >&2; exit 2;;
  esac
  shift
done
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && $build =~ ^[0-9]+$ ]] || { echo "Expected x.y.z version and integer build number" >&2; exit 2; }
identity="${SIGN_IDENTITY:--}"
if ((preview)); then
  if ((zip || dmg || sums)) || [[ "$identity" != "-" || -n "${NOTARY_PROFILE:-}${UPDATE_REPOSITORY:-}" ]]; then
    echo "--preview is for local development only. Distribution and update options are unavailable." >&2
    exit 2
  fi
  BUNDLE_ID=org.daybreak.preview
fi
if [[ -n "${NOTARY_PROFILE:-}" && "$identity" == '-' ]]; then echo "Signing identity is required for notarization" >&2; exit 2; fi
swift build --disable-keychain -c "$config" -Xswiftc -warnings-as-errors
bin="$(swift build --disable-keychain -c "$config" --show-bin-path)"
app=build/Daybreak.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/Daybreak" "$app/Contents/MacOS/"
mkdir -p "$app/Contents/Frameworks"
framework="$app/Contents/Frameworks/Sparkle.framework"
ditto "$bin/Sparkle.framework" "$framework"
metal="$app/Contents/Frameworks/llama.framework"
ditto "$bin/llama.framework" "$metal"
if [[ "$identity" == "-" ]]; then
  codesign --force --sign - "$metal"
else
  codesign --force --timestamp --options runtime --sign "$identity" "$metal"
fi
cp Resources/{llama-LICENSE,d3-LICENSE,d3-NOTICE} "$app/Contents/Resources/"
cp .build/artifacts/sparkle/Sparkle/LICENSE "$app/Contents/Resources/Sparkle-LICENSE"
cp -R Resources/Marks "$app/Contents/Resources/"
cp Resources/Sidebar.png "$app/Contents/Resources/"
# Optional public desktop client for an official distributor or a fork.
if [[ -n "${DAYBREAK_GOOGLE_CLIENT:-}" ]]; then
  python3 - "$DAYBREAK_GOOGLE_CLIENT" "$app/Contents/Resources/GoogleDesktopClient.json" <<'PYCLIENT'
import json, sys
with open(sys.argv[1]) as handle:
    spec = json.load(handle)['installed']
assert spec['client_id'].endswith('.apps.googleusercontent.com') and spec['client_secret']
with open(sys.argv[2], 'w') as handle:
    json.dump({'installed': {k: spec[k] for k in ('client_id', 'client_secret')}}, handle)
PYCLIENT
fi
cp scripts/daybreak-report scripts/daybreak "$app/Contents/Resources/"
cp -R Resources/Skills "$app/Contents/Resources/"
cp LICENSE THIRD_PARTY.md "$app/Contents/Resources/"
plist="$app/Contents/Info.plist"
cp Resources/Info.plist "$plist"
plutil -replace CFBundleShortVersionString -string "$version" "$plist"
plutil -replace CFBundleVersion -string "$build" "$plist"
plutil -replace DaybreakRepository -string "${GITHUB_REPOSITORY:-}" "$plist"
plutil -replace CFBundleIdentifier -string "${BUNDLE_ID:-org.daybreak.inbox}" "$plist"
if [[ -n "${UPDATE_REPOSITORY:-}" ]]; then
  [[ "$UPDATE_REPOSITORY" =~ ^[a-zA-Z0-9_-]+/[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ ]] || exit 2
  public_key=$(tr -d '[:space:]' < Resources/UpdatePublicKey.txt)
  [[ $(printf '%s' "$public_key" | base64 -D | wc -c) -eq 32 ]] || exit 2
  plutil -replace DaybreakRepository -string "$UPDATE_REPOSITORY" "$plist"
  plutil -insert SUPublicEDKey -string "$public_key" "$plist"
  plutil -insert SUFeedURL -string "https://github.com/$UPDATE_REPOSITORY/releases/latest/download/appcast.xml" "$plist"
  plutil -insert SUScheduledCheckInterval -integer 43200 "$plist"
  for option in SUEnableAutomaticChecks SUAutomaticallyUpdate SURequireSignedFeed SURequireFeedBundleIdentifier SUVerifyUpdateBeforeExtraction; do
    plutil -insert "$option" -bool YES "$plist"
  done
fi
swift scripts/icon.swift
iconutil --convert icns build/AppIcon.iconset -o "$app/Contents/Resources/AppIcon.icns"
if ((preview)); then
  plutil -replace CFBundleName -string "Daybreak Preview" "$plist"
  plutil -replace CFBundleDisplayName -string "Daybreak Preview" "$plist"
  ./scripts/sign-preview.sh
  codesign --verify --strict --deep --verbose=2 "$app"
  exit 0
fi
./scripts/package-app.sh "$version" "$zip" "$dmg" "$sums"
