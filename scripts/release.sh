#!/bin/bash
# GitHub-hosted runner only. Local builds use build-app.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]] || exit 2
: "${VERSION:?}" "${BUILD_NUMBER:?}" "${UPDATE_REPOSITORY:?}"
if [[ "$GITHUB_REPOSITORY" == maccman/daybreak ]]; then
  REQUIRE_NOTARIZATION=true
  : "${APPLE_TEAM_ID:?Missing release environment variable}"
  [[ "$APPLE_TEAM_ID" =~ ^[A-Z0-9]{10}$ && "${APPLE_SIGNING_IDENTITY:-}" == *" ($APPLE_TEAM_ID)" ]] || {
    echo "Expected the Daybreak Developer ID identity for $APPLE_TEAM_ID." >&2
    exit 1
  }
  test "$(plutil -extract DaybreakSourceRevision raw build/Daybreak.app/Contents/Info.plist)" = "$GITHUB_SHA"
fi
apple="${APPLE_CERTIFICATE_P12_BASE64:-}${APPLE_SIGNING_IDENTITY:-}${APPLE_CERTIFICATE_PASSWORD:-}${ASC_KEY_ID:-}${ASC_ISSUER_ID:-}${ASC_PRIVATE_KEY_BASE64:-}"
if [[ -n "$apple" || "${REQUIRE_NOTARIZATION:-}" == true ]]; then
  # Never silently downgrade a missing or partially configured signing identity.
  : "${APPLE_CERTIFICATE_P12_BASE64:?}" "${APPLE_CERTIFICATE_PASSWORD:?}" "${APPLE_SIGNING_IDENTITY:?}"
  : "${ASC_KEY_ID:?}" "${ASC_ISSUER_ID:?}" "${ASC_PRIVATE_KEY_BASE64:?}"
  [[ "$APPLE_SIGNING_IDENTITY" == "Developer ID Application:"* ]] || exit 2
  umask 077
  cert="$RUNNER_TEMP/certificate.p12"
  asc="$RUNNER_TEMP/AuthKey.p8"
  keychain="$RUNNER_TEMP/signing.keychain-db"
  pass="$(openssl rand -hex 32)"
  trap 'security delete-keychain "$keychain" || true; rm -f "$cert" "$asc"' EXIT
  printf '%s' "$APPLE_CERTIFICATE_P12_BASE64" | base64 -D > "$cert"
  printf '%s' "$ASC_PRIVATE_KEY_BASE64" | base64 -D > "$asc"
  security create-keychain -p "$pass" "$keychain"
  security set-keychain-settings -lut 7200 "$keychain"
  security unlock-keychain -p "$pass" "$keychain"
  security import "$cert" -k "$keychain" -P "$APPLE_CERTIFICATE_PASSWORD" -T /usr/bin/codesign
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$pass" "$keychain" >/dev/null
  security list-keychains -d user -s "$keychain" login.keychain-db
  export SIGN_IDENTITY="$APPLE_SIGNING_IDENTITY" NOTARY_PROFILE=daybreak-release NOTARY_KEYCHAIN="$keychain"
  xcrun notarytool store-credentials "$NOTARY_PROFILE" --keychain "$keychain" \
    --key "$asc" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID"
  rm -f "$cert" "$asc"
  unset APPLE_CERTIFICATE_P12_BASE64 APPLE_CERTIFICATE_PASSWORD ASC_PRIVATE_KEY_BASE64 apple pass
  umask 022
else
  echo '::notice::Building an ad hoc signed app. Updates still require the Daybreak Ed25519 key.'
fi
if [[ "$GITHUB_REPOSITORY" == maccman/daybreak ]]; then
  ./scripts/package-app.sh "$VERSION" 1 1 0
else
  ./scripts/build-app.sh release --version "$VERSION" --build-number "$BUILD_NUMBER" --zip --dmg
fi
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  xcrun stapler validate build/Daybreak.app
  xcrun stapler validate "build/Daybreak-$VERSION-macOS.dmg"
  echo 'Developer ID signed and notarized by Apple.' >build/installation.md
else
  echo '**Ad hoc signed build.** This release has no Apple notarization. Gatekeeper may block the download. You can build the tagged source with Xcode 26 and ./scripts/build-app.sh release.' >build/installation.md
fi
echo >>build/installation.md
echo 'For Apple Silicon running macOS 26+. Drag Daybreak into Applications. The app verifies future updates using a dedicated Ed25519 key.' >>build/installation.md
