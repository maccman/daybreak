#!/bin/bash
# Sign only the final ZIP. Sparkle reads the application version and ID from the archive.
set -euo pipefail
cd "$(dirname "$0")/.."
repo="${UPDATE_REPOSITORY:?Set UPDATE_REPOSITORY to owner/repository}"
version="${1:?Provide a release version}"
[[ "$repo" =~ ^[a-zA-Z0-9_-]+/[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ && "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 2
tools=.build/artifacts/sparkle/Sparkle/bin
zip="Daybreak-$version-macOS.zip"
feed=$(mktemp -d build/feed.XXXXXX)
trap 'rm -rf "$feed"' EXIT
cp "build/$zip" "$feed/"
if [[ -n "${SPARKLE_PRIVATE_KEY:-}" ]]; then
  signing=(--ed-key-file -)
else
  signing=(--account "${SPARKLE_ACCOUNT:?Set the Sparkle Keychain account for local signing}")
fi
sign() {
  # The private key is never a command-line argument or part of an uploaded artifact.
  printf '%s\n' "${SPARKLE_PRIVATE_KEY:-}" | "$tools/$1" "${signing[@]}" "${@:2}"
}
sign generate_appcast --maximum-deltas 0 --download-url-prefix "https://github.com/$repo/releases/download/v$version/" \
  --link "https://github.com/$repo/releases/tag/v$version" "$feed"
sign sign_update --verify "$feed/appcast.xml"
cp "$feed/appcast.xml" build/appcast.xml
swift scripts/verify-update.swift build "$repo" "$version"
(cd build && shasum -a 256 "$zip" "Daybreak-$version-macOS.dmg" appcast.xml > SHA256SUMS.txt)
