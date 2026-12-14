#!/bin/bash
# GitHub-hosted runner only. Local builds use build-app.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]] || exit 2
: "${VERSION:?}" "${BUILD_NUMBER:?}" "${UPDATE_REPOSITORY:?}"
apple="${APPLE_CERTIFICATE_P12_BASE64:-}${APPLE_SIGNING_IDENTITY:-}${APPLE_CERTIFICATE_PASSWORD:-}${ASC_KEY_ID:-}${ASC_ISSUER_ID:-}${ASC_PRIVATE_KEY_BASE64:-}"
if [[ -n "$apple" || "${REQUIRE_NOTARIZATION:-}" == true ]]; then
  # Never silently downgrade a missing or partially configured signing identity.
  : "${APPLE_CERTIFICATE_P12_BASE64:?}" "${APPLE_CERTIFICATE_PASSWORD:?}" "${APPLE_SIGNING_IDENTITY:?}"
  : "${ASC_KEY_ID:?}" "${ASC_ISSUER_ID:?}" "${ASC_PRIVATE_KEY_BASE64:?}"
  [[ "$APPLE_SIGNING_IDENTITY" == "Developer ID Application:"* ]] || exit 2
  umask 077
  cert="$RUNNER_TEMP/certificate.p12"
  asc="$RUNNER_TEMP/AuthKey_$ASC_KEY_ID.p8"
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
  security list-keychains -d user -s "$keychain"
  security default-keychain -d user -s "$keychain"
  export SIGN_IDENTITY="$APPLE_SIGNING_IDENTITY" NOTARY_PROFILE=daybreak-release
  xcrun notarytool store-credentials "$NOTARY_PROFILE" --key "$asc" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID"
  unset APPLE_CERTIFICATE_P12_BASE64 APPLE_CERTIFICATE_PASSWORD ASC_PRIVATE_KEY_BASE64 apple
  umask 022
else
  echo '::notice::Building an ad hoc signed app. Updates still require the Daybreak Ed25519 key.'
fi
./scripts/build-app.sh release --version "$VERSION" --build-number "$BUILD_NUMBER" --zip --dmg
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  xcrun stapler validate build/Daybreak.app
  xcrun stapler validate "build/Daybreak-$VERSION-macOS.dmg"
  echo 'Developer ID signed and notarized by Apple.' >build/installation.md
else
  echo '**Ad hoc signed build.** This release has no Apple notarization. Gatekeeper may block the download. You can build the tagged source with Xcode 26 and ./scripts/build-app.sh release.' >build/installation.md
fi
echo >>build/installation.md
echo 'For Apple Silicon running macOS 26+. Drag Daybreak into Applications. The app verifies future updates using a dedicated Ed25519 key.' >>build/installation.md
