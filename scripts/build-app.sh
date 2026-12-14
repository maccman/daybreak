#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
config=release
if [[ $# -gt 0 && ( "$1" == debug || "$1" == release ) ]]; then config=$1; shift; fi
version=0.1.0
build=1
zip=0
dmg=0
sums=0
while [[ $# -gt 0 ]]; do
  case $1 in
    --version) version=$2; shift;;
    --build-number) build=$2; shift;;
    --zip) zip=1;;
    --dmg) dmg=1;;
    --checksums) sums=1;;
    *) echo "Unknown option: $1" >&2; exit 2;;
  esac
  shift
done
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && $build =~ ^[0-9]+$ ]] || { echo "Expected x.y.z version and integer build number" >&2; exit 2; }
identity="${SIGN_IDENTITY:--}"
if [[ -n "${NOTARY_PROFILE:-}" && "$identity" == '-' ]]; then echo "Signing identity is required for notarization" >&2; exit 2; fi
swift build -c "$config" -Xswiftc -warnings-as-errors
bin="$(swift build -c "$config" --show-bin-path)"
app=build/Daybreak.app
stem="Daybreak-$version-macOS"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/Daybreak" "$app/Contents/MacOS/"
cp -R Resources/Marks "$app/Contents/Resources/"
cp scripts/daybreak-report "$app/Contents/Resources/"
cp LICENSE THIRD_PARTY.md "$app/Contents/Resources/"
plist="$app/Contents/Info.plist"
cp Resources/Info.plist "$plist"
plutil -replace CFBundleShortVersionString -string "$version" "$plist"
plutil -replace CFBundleVersion -string "$build" "$plist"
plutil -replace DaybreakRepository -string "${GITHUB_REPOSITORY:-}" "$plist"
plutil -replace CFBundleIdentifier -string "${BUNDLE_ID:-org.daybreak.inbox}" "$plist"
bundle="$(plutil -extract CFBundleIdentifier raw "$plist")"
swift scripts/icon.swift
iconutil --convert icns build/AppIcon.iconset -o "$app/Contents/Resources/AppIcon.icns"
if [[ "$identity" == "-" ]]; then
  codesign --force --sign - "$app"
else
  codesign --force --timestamp --options runtime --sign "$identity" "$app"
fi
codesign --verify --strict --deep --verbose=2 "$app"
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  ditto -c -k --keepParent "$app" build/submit.zip
  xcrun notarytool submit build/submit.zip --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$app"
  rm build/submit.zip
fi
cd build
files=()
if ((zip)); then
  ditto -c -k --sequesterRsrc --keepParent Daybreak.app "$stem.zip"
  files+=("$stem.zip")
fi
if ((dmg)); then
  staging="$(mktemp -d)"
  trap 'rm -rf "$staging"' EXIT
  ditto Daybreak.app "$staging/Daybreak.app"
  ln -s /Applications "$staging/Applications"
  hdiutil create -ov -format UDZO -fs HFS+ -volname Daybreak -srcfolder "$staging" "$stem.dmg"
  if [[ "$identity" != "-" ]]; then codesign --force --sign "$identity" --identifier "$bundle.dmg" --timestamp "$stem.dmg"; fi
  if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    xcrun notarytool submit "$stem.dmg" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$stem.dmg"
  fi
  files+=("$stem.dmg")
fi
if ((sums)); then
  ((zip || dmg)) || { echo "Choose --zip and/or --dmg for checksums" >&2; exit 2; }
  shasum -a 256 "${files[@]}" > SHA256SUMS.txt
fi
