#!/bin/bash
# This script changes the default keychain on a disposable GitHub-hosted macOS runner.
set -euo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]] || { echo "Use build-app.sh for local releases" >&2; exit 2; }
[[ "${GITHUB_REF_NAME:-}" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Expected vX.Y.Z" >&2; exit 2; }
# Fail closed if release credentials are incomplete.
: "${CERTIFICATE_BASE64:?}" "${CERTIFICATE_PASSWORD:?}" "${SIGN_IDENTITY:?}" "${APPLE_ID:?}" "${APPLE_PASSWORD:?}" "${APPLE_TEAM_ID:?}" "${BUNDLE_ID:?}"
[[ "$SIGN_IDENTITY" != "-" ]]
cert="$RUNNER_TEMP/certificate.p12"
keychain="$RUNNER_TEMP/signing.keychain-db"
pass="$(openssl rand -hex 32)"
trap 'security delete-keychain "$keychain" || true; rm -f "$cert"' EXIT
printf '%s' "$CERTIFICATE_BASE64" | base64 -D > "$cert"
security create-keychain -p "$pass" "$keychain"
security set-keychain-settings -lut 7200 "$keychain"
security unlock-keychain -p "$pass" "$keychain"
security import "$cert" -k "$keychain" -P "$CERTIFICATE_PASSWORD" -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$pass" "$keychain" > /dev/null
security list-keychains -d user -s "$keychain"
security default-keychain -d user -s "$keychain"
export NOTARY_PROFILE=daybreak-release
xcrun notarytool store-credentials "$NOTARY_PROFILE" --apple-id "$APPLE_ID" --password "$APPLE_PASSWORD" --team-id "$APPLE_TEAM_ID"
unset CERTIFICATE_BASE64 CERTIFICATE_PASSWORD APPLE_PASSWORD
./scripts/build-app.sh release --version "${GITHUB_REF_NAME#v}" --build-number "$GITHUB_RUN_NUMBER" --zip --dmg --checksums
(cd build && shasum -a 256 -c SHA256SUMS.txt && xcrun stapler validate Daybreak.app && xcrun stapler validate Daybreak-*-macOS.dmg)
