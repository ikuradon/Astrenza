# Astrenza

Astrenza is a [Nostr](https://nostr.com) client for iPhone, built with SwiftUI for iOS 26 and later.
It aims for a fast, gesture-driven timeline, multiple accounts and fine-grained mute filters.

## Status

Early development. The app opens a read-only account (an npub or a NIP-05 address) and shows its home
timeline from real relays; the rest of the v1 plan ([`docs/plan/v1-plan.md`](docs/plan/v1-plan.md)) is not
built yet, and there are no released builds.

## Build

Requirements:

- Xcode 26.6 or later with the iOS 26 SDK, and an iOS 26 simulator runtime
- [SwiftLint](https://github.com/realm/SwiftLint) (`brew install swiftlint`); `swift-format` ships with Xcode

No signing team is needed for simulator builds. The `make` targets and CI turn signing off.

To run the app on a device from Xcode, set your development team once. You need an Apple account added in Xcode
(Settings > Accounts) and Developer Mode turned on for the device.

1. Copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` (git ignores it; each clone needs its own copy).
2. Replace `YOUR_TEAM_ID` with your 10-character team ID. It is listed under Membership details on
   developer.apple.com, and it is the Organizational Unit of your "Apple Development" certificate in Keychain Access.
3. Open `Astrenza.xcodeproj`, pick your device and Run. Xcode signs the app automatically.

Leave the team field in the Signing & Capabilities tab alone: setting it there writes your team into the project file,
and that value wins over `Config/Local.xcconfig`. If you already picked a team there, check `git diff` and then undo
that change with `git restore Astrenza.xcodeproj/project.pbxproj`.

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

## Timeline row-stability spike

The M1 spike (plan section 4.5) compares timeline list implementations with an in-process anchor
probe. Launching the app with `-TimelineSpike YES` shows the spike harness instead of the app; see
`Astrenza/Timeline/Harness/TimelineSpikeConfiguration.swift` for all launch arguments.

```sh
# Run the probe in the app on a simulator without XCTest (real drags and flings are skipped):
make spike-probe IMPL=naive SEEDS=1-5 SCENARIO=full EXPECT=fail
make spike-probe IMPL=naive SEEDS=1-5 SCENARIO=staticOnly FAULT=transient:2 EXPECT=fail

# UI tests (real drags and flings, faults injected mid-fling, relaunch restore, smoothness);
# TIMELINE_IMPL selects the implementation for the full anchor-probe test:
make test-ui TIMELINE_IMPL=collection TIMELINE_SEEDS=1-20
```

Real flings are judged against an exponential decay calibrated per phase. Frames that arrive late
(hitches) open a short window in which the scroll view may lag and catch up; samples in it are judged
against an envelope instead of frame by frame, except right after a height change, where every sample is
judged against the decay curve (`Packages/AstrenzaKit/Sources/TimelineSpikeKit/FlingJudge.swift`).

The timeline checks run in three tiers (plan 4.5 d). CI runs only deterministic checks, including a
frame-stepped simulation of the timeline container (`AstrenzaTests/Timeline/Simulation`). The live probe
depends on frame timing and runs locally before every pull request that touches the timeline; paste its
summary into the pull request:

```sh
make gate-local DESTINATION='platform=iOS Simulator,name=iPhone 17'
```

With a second simulator, `GATE_DESTINATION_B` splits the gate's steps over the two (both given by `id=`); see
`AGENTS.md`.

Smoothness (hitch ratio) and fling feel are checked by hand on a device.

## Project layout

| Path | Contents |
| --- | --- |
| `Astrenza/` | SwiftUI app target |
| `AstrenzaTests/` | App unit tests (Swift Testing) |
| `AstrenzaUITests/` | UI tests (XCUITest), including the timeline anchor probe |
| `scripts/` | Developer scripts (timeline probe runner and report printer) |
| `Packages/AstrenzaKit/` | Local Swift package with UI-free modules |
| `docs/` | Plans and design decisions |

## License

[MIT](LICENSE) © 2026 ikuradon
