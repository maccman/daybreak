# Contributing

Open `Package.swift` in Xcode or build from Terminal. Keep provider logic and other testable behavior in DaybreakCore. SwiftUI views, Keychain and browser sign-in live in Daybreak.

Before submitting a change, run

```sh
xcrun swift-format format --in-place --recursive Sources Tests
swift test --disable-keychain -Xswiftc -warnings-as-errors
./scripts/build-app.sh debug
open build/Daybreak.app
```

Use fixture data and stub transports in tests. Avoid real credentials, raw inbox files and personal screenshots. For a new connector, cover both imports and outbound requests, verify the exact reply destination, and include at least one failure case. Keep external writes behind the review step.

For interface changes, check both appearances, keyboard navigation, sample reset, an empty list, a long subject and a resized window. Describe the behavior you verified and any remaining limitations.
