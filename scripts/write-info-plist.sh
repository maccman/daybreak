#!/bin/bash
# Use the tagged settings for both source builds and apps promoted from main CI.
set -euo pipefail
cd "$(dirname "$0")/.."
version=${1:?}
build=${2:?}
app=build/Daybreak.app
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
