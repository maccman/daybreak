#!/bin/bash
# Package an already built app. The signing runner never needs to compile or run it.
set -euo pipefail
cd "$(dirname "$0")/.."
version=${1:?}
zip=${2:?}
dmg=${3:?}
sums=${4:?}
app=build/Daybreak.app
framework="$app/Contents/Frameworks/Sparkle.framework"
llama="$app/Contents/Frameworks/llama.framework"
bundle=$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")
stem="Daybreak-$version-macOS"
identity="${SIGN_IDENTITY:--}"
notarize() {
  local options=(--keychain-profile "$NOTARY_PROFILE" --wait)
  if [[ -n "${NOTARY_KEYCHAIN:-}" ]]; then options+=(--keychain "$NOTARY_KEYCHAIN"); fi
  xcrun notarytool submit "$1" "${options[@]}"
  xcrun stapler staple "$2"
}
if [[ "$identity" == "-" ]]; then
  codesign --force --sign - "$llama"
  codesign --force --sign - "$app"
else
  codesign --force --timestamp --options runtime --sign "$identity" "$llama"
  # Sign from the innermost Sparkle services out. Preserve the entitlements set by Sparkle.
  nested="$framework/Versions/B"
  for component in "$nested"/XPCServices/*.xpc "$nested/Autoupdate" "$nested/Updater.app" "$framework"; do
    codesign --force --timestamp --options runtime --preserve-metadata=entitlements --sign "$identity" "$component"
  done
  codesign --force --timestamp --options runtime --sign "$identity" "$app"
fi
codesign --verify --strict --deep --verbose=2 "$app"
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  ditto -c -k --keepParent "$app" build/submit.zip
  notarize build/submit.zip "$app"
  rm build/submit.zip
fi
cd build
files=()
if ((zip)); then
  # Test archives must contain only Daybreak.app, without __MACOSX sidecars.
  resources=--sequesterRsrc
  if [[ "$identity" == "-" && -z "${UPDATE_REPOSITORY:-}" ]]; then resources=--norsrc; fi
  ditto -c -k "$resources" --keepParent Daybreak.app "$stem.zip"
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
    notarize "$stem.dmg" "$stem.dmg"
  fi
  files+=("$stem.dmg")
fi
if ((sums)); then
  ((zip || dmg)) || { echo "Choose --zip and/or --dmg for checksums" >&2; exit 2; }
  shasum -a 256 "${files[@]}" > SHA256SUMS.txt
fi
