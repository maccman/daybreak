# Releasing Daybreak

The source builds on macOS 26 with Xcode 26 and Swift 6.2+. The script packages the host architecture. Use an Apple Silicon runner for arm64.

## Local build

```sh
swift test -Xswiftc -warnings-as-errors
./scripts/build-app.sh release --version 0.1.0 --build-number 1 --zip --dmg --checksums
(cd build && shasum -a 256 -c SHA256SUMS.txt)
codesign --verify --deep --strict --verbose=2 build/Daybreak.app
hdiutil verify build/Daybreak-0.1.0-macOS.dmg
```

The artifacts are `Daybreak.app`, a compressed disk image with an Applications link, a ZIP and `SHA256SUMS.txt`. Ad hoc signing is the local default. It verifies bundle integrity on disk but establishes no developer identity. Gatekeeper may block an ad hoc build downloaded from the internet. To run a local checkout, build from source with the script.

## Developer ID build

Use a Developer ID Application certificate with a private key. Follow [Apple’s notarization guide](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) to set up an `xcrun notarytool` keychain profile. Supply your own release metadata.

```sh
export SIGN_IDENTITY="Developer ID Application: Your Name (YOURTEAMID)"
export NOTARY_PROFILE="your-notary-profile"
export GITHUB_REPOSITORY="your-org/daybreak"
export BUNDLE_ID="com.yourorg.daybreak"
./scripts/build-app.sh release --version 1.0.0 --build-number 2 --zip --dmg --checksums
xcrun stapler validate build/Daybreak.app
xcrun stapler validate build/Daybreak-1.0.0-macOS.dmg
spctl --assess --type execute -vv build/Daybreak.app
```

Keep the bundle identifier and Apple team stable. Signing enables the hardened runtime. The script submits the app for notarization, staples its ticket before archiving, then signs, notarizes and staples the DMG. It hashes the final files.

## GitHub Actions

The Swift workflow builds and tests pushes to main and pull requests. The Release workflow runs for `vX.Y.Z` tags. Before pushing a release tag, create a protected `release` environment with repository variable `BUNDLE_ID` and these secrets.

| Secret | Value |
| --- | --- |
| CERTIFICATE_BASE64 | Base64 of a password-protected Developer ID Application .p12 export containing its private key |
| CERTIFICATE_PASSWORD | Password for that export |
| SIGN_IDENTITY | Full Developer ID Application identity |
| APPLE_ID | Apple account used for notarization |
| APPLE_TEAM_ID | Apple developer team identifier |
| APPLE_PASSWORD | App-specific password for notarization |

Restrict who can create version tags. Review the tagged code before letting it use signing secrets. The workflow uses a temporary keychain on a disposable GitHub-hosted Mac. It requires signing credentials, runs the tests, validates the tickets and publishes the DMG, ZIP and checksums to GitHub Releases. `scripts/release.sh` is intended only for that runner. Never commit key material.

## Update checks

With `GITHUB_REPOSITORY` set during packaging, Daybreak can check the public GitHub Releases endpoint at launch or from Settings. Users can turn off launch checks. Builds without a repository do not check for updates.

Only newer numeric release tags with matching DMG and checksum assets qualify. A Developer ID build offers **Verify & Open Installer**. It checks the SHA-256 digest, Apple Developer ID signature, team and disk-image identifier before opening the DMG. The user installs by dragging the app into Applications. There is no automatic replacement of a running app. For an ad hoc build use the release link or rebuild from source.
