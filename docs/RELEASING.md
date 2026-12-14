# Releasing Daybreak

## Publish a version

The [build workflow](https://github.com/maccman/daybreak/actions/workflows/ci.yml) tests and packages every push to main and every pull request on Apple Silicon. The **Daybreak-macOS** artifact contains a zipped test app and checksums for 14 days. Test builds do not subscribe to the production update feed.

After CI is green, tag the tested commit on main. Use a higher version than the last release. For example, to publish 0.2.1 from a clean checkout:

```sh
git switch main
git pull --ff-only
git tag v0.2.1
git push origin v0.2.1
```

[Release](https://github.com/maccman/daybreak/actions/workflows/release.yml) runs automatically. To retry a failed release, rerun the job, or manually dispatch the workflow with the **tag** as the ref. The workflow rejects commits outside the history of main. It runs the tests, builds the app, packages a ZIP and DMG, signs the update feed and ZIP, checks the public key and publishes all assets together. GitHub supplies source archives. Do not move or reuse published tags.

Versions have three numeric components from 0 to 999. `scripts/version.sh` maps them to an increasing Sparkle build number using `major × 1,000,000 + minor × 1,000 + patch + 1`.

## Update signing

Release builds read [the latest signed appcast](https://github.com/maccman/daybreak/releases/latest/download/appcast.xml) from GitHub. The feed points to a versioned ZIP. Sparkle requires the app's bundle identifier and a signed feed, then verifies the ZIP before extraction. The app checks every 12 hours and can install on quit. Users can manage these options in Settings or use **Daybreak → Check for Updates…**.

GitHub’s `release` environment is restricted to `v*` tags. Its `SPARKLE_PRIVATE_KEY` secret is used only by the step that signs and verifies the appcast. The corresponding public key is in `Resources/UpdatePublicKey.txt`. The original signing Mac also holds a copy in Keychain under the Sparkle account `maccman.daybreak.sparkle`. Back up this key securely. Replacing the public key alone will break updates for existing installs. Follow [Sparkle’s key rotation guidance](https://sparkle-project.org/documentation/).

For a fork, use your own bundle identifier, repository, release environment and Sparkle signing key. Use the tools shipped with the pinned Swift package after resolving dependencies. Never commit exported private keys.

```sh
swift package --disable-keychain resolve
tools=.build/artifacts/sparkle/Sparkle/bin
"$tools/generate_keys" --account your.unique.account
"$tools/generate_keys" --account your.unique.account -p > Resources/UpdatePublicKey.txt
```

Use Keychain Access to securely back up the generated private key and set its value as the `SPARKLE_PRIVATE_KEY` environment secret. [Sparkle’s publishing guide](https://sparkle-project.org/documentation/publishing/) describes its signing format.

## Apple signing and notarization

Sparkle signing is independent of Apple Developer ID. With no Apple credentials, builds use ad hoc code signing and the release notes warn about Gatekeeper. To distribute notarized builds, add the following secrets to [the release environment](https://github.com/maccman/daybreak/settings/environments). These names match Cue.

| Secret | Value |
| --- | --- |
| APPLE_CERTIFICATE_P12_BASE64 | Base64-encoded Developer ID Application .p12 with private key |
| APPLE_CERTIFICATE_PASSWORD | Password protecting that export |
| APPLE_SIGNING_IDENTITY | Full Developer ID Application identity |
| ASC_KEY_ID | App Store Connect team API key identifier |
| ASC_ISSUER_ID | Team issuer UUID |
| ASC_PRIVATE_KEY_BASE64 | Base64-encoded contents of the .p8 key |

Set the environment variable `REQUIRE_NOTARIZATION` to `true` when enabling Apple signing. This prevents publication if all credentials are later removed. Partial configuration always stops publication. Keep the bundle ID and Apple team stable.

The workflow creates an ephemeral keychain on a GitHub-hosted Mac, signs nested framework components and the app with the hardened runtime, then notarizes and staples the app before archiving. It also signs, notarizes and staples the DMG. See [Apple’s notarization guide](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).

## Local packaging and verification

```sh
swift test --disable-keychain --force-resolved-versions -Xswiftc -warnings-as-errors
./scripts/build-app.sh release --version 0.2.0 --build-number 2001 --zip --dmg --checksums
(cd build && shasum -a 256 -c SHA256SUMS.txt)
codesign --verify --deep --strict --verbose=2 build/Daybreak.app
hdiutil verify build/Daybreak-0.2.0-macOS.dmg
```

For local Developer ID signing, provide `SIGN_IDENTITY` and a `NOTARY_PROFILE` previously saved with `xcrun notarytool store-credentials`. For a release rehearsal only, set `UPDATE_REPOSITORY` to the chosen GitHub owner/repository when packaging, then run `scripts/appcast.sh 0.2.0` with that variable and `SPARKLE_ACCOUNT` set to the appropriate Keychain account. The script signs both artifacts and verifies them without publishing.

To independently verify a downloaded update ZIP against the public key, put it next to the downloaded appcast and run the following from the matching checkout. This validates the ZIP signature and expected enclosure metadata. Sparkle separately checks the feed signature during the in-app update.

```sh
swift scripts/verify-update.swift /path/to/downloads maccman/daybreak 0.2.0
```
