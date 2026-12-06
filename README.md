# Astrenza

Astrenza is a [Nostr](https://nostr.com) client for iPhone, built with SwiftUI for iOS 26 and later.
It aims for a fast, gesture-driven timeline, multiple accounts and fine-grained mute filters.

## Status

Early development. The repository holds the app skeleton and the v1 plan
([`docs/plan/v1-plan.md`](docs/plan/v1-plan.md)); there are no user-facing features yet and no
released builds.

## Build

Requirements:

- Xcode 26.6 or later with the iOS 26 SDK, and an iOS 26 simulator runtime
- [SwiftLint](https://github.com/realm/SwiftLint) (`brew install swiftlint`); `swift-format` ships with Xcode

No signing team is needed for simulator builds.

```sh
make lint    # SwiftLint and swift-format, both strict
make build   # build the app for the iOS simulator
make test    # package tests on macOS, then app tests on the simulator
make format  # apply swift-format and SwiftLint autocorrect
```

The simulator defaults to `platform=iOS Simulator,name=iPhone 17,OS=26.5`. Override it with
`DESTINATION`, for example:

```sh
make test DESTINATION='platform=iOS Simulator,name=iPhone 17 Pro,OS=26.5'
```

## Project layout

| Path | Contents |
| --- | --- |
| `Astrenza/` | SwiftUI app target |
| `AstrenzaTests/` | App unit tests (Swift Testing) |
| `Packages/AstrenzaKit/` | Local Swift package with UI-free modules |
| `docs/` | Plans and design decisions |

## License

[MIT](LICENSE) © 2026 ikuradon
