# Contributing

Open `Package.swift` in Xcode 26 or [build from Terminal](README.md#build-from-source). Swift Package Manager resolves the pinned versions of Sparkle and llama.cpp. The build script packages the icon, service marks, helper and release metadata. Local builds use ad hoc signing by default. See the [release guide](docs/RELEASING.md) for distribution builds.

- `Sources/Rocket` contains SwiftUI views, AppKit integration, Sparkle updates, Keychain access and Google sign-in.
- `Sources/RocketCore` contains the data model, inbox rules, storage, connectors, report import and CLI runner. Keep provider logic and other testable behavior here.
- `Sources/RocketMetal` contains the local search encoder, optional d3 downloader and Metal runtime.

## Build and test

Before submitting a change, run

```sh
xcrun swift-format format --in-place --recursive Sources Tests
swift test --disable-keychain -Xswiftc -warnings-as-errors
./scripts/build-app.sh debug
open build/Rocket.app
```

To include the offline MiniLM retrieval tests, run `./scripts/search-model.sh` before `swift test`. The script caches the verified test model under `.build/`. The Swift test job runs it automatically. App builds omit the model. To test related results in the app, choose **Settings → General → Semantic search → Download & Enable**. Once indexing finishes, search the sample inbox for **shipping status** and check for Parcel Post.

Use fixture data and stub transports in tests. Avoid real credentials, raw inbox files and personal screenshots. For a new connector, cover both imports and outbound requests, verify the exact reply destination, and include at least one failure case. Keep Gmail delivery behind Send and the Undo countdown. Require confirmation before sending replies through any new connector.

For interface changes, check both appearances, keyboard navigation, sample reset, an empty list, a long subject and a resized window. Describe the behavior you verified and any remaining limitations.

## Local Preview

For development with a connected mailbox, use a trusted checkout and run

```sh
./scripts/build-app.sh debug --preview
open build/Rocket.app
```

Quit Preview before replacing it. Keep `--preview` for both debug and release configurations. It uses `app.rocket.preview` and the `~/Library/Application Support/Rocket Preview` data folder. Changing just the bundle ID or signing the finished app again with `codesign --sign -` loses the stable identity.

On first use, the script creates **Rocket Preview Local Development**, a self-signed, code-signing-only certificate with a non-extractable private key in the login keychain. The script grants signing access to `/usr/bin/codesign` and leaves system certificate trust and existing account permissions alone. Preview builds cannot be packaged for distribution by this option.

If Preview shows **Gmail needs Keychain access**, choose **Allow Access** to initiate a read. Automatic sync uses a noninteractive lookup. The small LoginKeychain compatibility target also covers the file-based login keychain. It restores the previous interaction policy immediately after the lookup and leaves the item's access list alone.

macOS may ask for approval once per existing Preview credential. Check that the request is for the expected app and item. **Always Allow** lets subsequent builds with the same [signing requirement](https://developer.apple.com/library/archive/documentation/Security/Conceptual/CodeSigningGuide/AboutCS/AboutCS.html) retain that approval. Only use this identity for code you trust with those credentials. To retire it, remove the named certificate and its private key in Keychain Access. A new identity will require fresh approvals.
