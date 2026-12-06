# Astrenza

Astrenza is a [Nostr](https://nostr.com) client for iOS and iPadOS 26 and later, built with SwiftUI.

The repository currently holds the app skeleton only. Product features land in later changes.
Planning documents live in [`docs/`](docs/); the v1 plan is [`docs/plan/v1-plan.md`](docs/plan/v1-plan.md).

## Requirements

- Xcode 26.6 or 27.0 (both verified; CI currently uses Xcode 26.6) with the iOS 26 SDK or later
- An iOS 26.x simulator runtime (verified with iOS 26.5)
- [SwiftLint](https://github.com/realm/SwiftLint) (`brew install swiftlint`)
- `swift-format` ships with Xcode (`xcrun swift-format`)

No signing team or provisioning profile is needed for simulator builds.

## Layout

| Path | Contents |
| --- | --- |
| `Astrenza/` | SwiftUI app target |
| `AstrenzaTests/` | App unit tests (Swift Testing) |
| `Packages/AstrenzaKit/` | Local Swift package with UI-free modules (`AstrenzaCore`) |
| `Astrenza.xcodeproj` | Xcode project; folders are file-system synchronized, so new files need no project edits |

## Build, test, lint

```sh
make lint          # swiftlint --strict and swift-format lint --strict
make format        # apply swift-format and swiftlint autocorrect
make build         # build the app for the iOS simulator
make test          # swift test in AstrenzaKit, then app tests on the simulator
```

The simulator defaults to `platform=iOS Simulator,name=iPhone 17,OS=26.5`. Override it with
`DESTINATION`, for example:

```sh
make test DESTINATION='platform=iOS Simulator,name=iPhone 17 Pro,OS=26.5'
```

Package logic can also be tested on macOS directly:

```sh
cd Packages/AstrenzaKit && swift test
```

## CI

GitHub Actions (`.github/workflows/ci.yml`) runs `make lint`, `swift test` for AstrenzaKit, and the
app build and tests on a `macos-26` runner. The simulator is picked at run time from the available
iOS 26.x runtimes.
