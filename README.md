# Astrenza

Astrenza is a [Nostr](https://nostr.com) client for iPhone, built with SwiftUI for iOS 27 and later.
It aims for a fast, gesture-driven timeline, multiple accounts and fine-grained mute filters.

## Status

In development, no released builds. The app opens accounts to read (an npub or a NIP-05 address) or to write (a private
key, or a remote signer with NIP-46). It has a home timeline that keeps the place, timelines of one's own, conversations,
profiles, mentions, search, direct messages, lists, mutes and zaps, in English and Japanese. What it does, and what it is
meant to become, is in [`docs/spec.md`](docs/spec.md).

## Build

Requirements:

- macOS 27 or later, which the package's tests and tools are built for (Xcode 27 alone also runs on macOS 26)
- Xcode 27 or later with the iOS 27 SDK, and an iOS 27 simulator runtime
- [SwiftLint](https://github.com/realm/SwiftLint) (`brew install swiftlint`); `swift-format` ships with Xcode

No signing team is needed for simulator builds: the `make` targets and CI sign them ad hoc.

To run the app on a device from Xcode, set your development team once. You need an Apple account added in Xcode
(Settings > Accounts) and Developer Mode turned on for the device.

1. Copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` (git ignores it; each clone needs its own copy).
2. Replace `YOUR_TEAM_ID` with your 10-character team ID. It is listed under Membership details on
   developer.apple.com, and it is the Organizational Unit of your "Apple Development" certificate in Keychain Access.
3. With any team but the app's own, name a bundle id of yours there too (`ASTRENZA_BUNDLE_ID`): Apple gives each id to
   one team.
4. Open `Astrenza.xcodeproj`, pick your device and Run. Xcode signs the app automatically.

The two schemes put two apps on the phone, which stand beside each other and share nothing
([decision 0019](docs/decisions/0019-the-apps-id.md)). An account is entered in each of them.

| Scheme | App | |
| --- | --- | --- |
| "Astrenza for daily use" | Astrenza | The one to use every day: a Release build, without the debugger |
| "Astrenza" | Astrenza Dev, with an orange icon | For working on the code: a Debug build, which takes about twice as long to start |

Leave the team and the bundle id in the Signing & Capabilities tab alone: setting one there writes it into the project
file, and that value wins over `Config/Local.xcconfig`. If you already did, check `git diff` and then undo that change
with `git restore Astrenza.xcodeproj/project.pbxproj`.

### A build for TestFlight

1. Pick the scheme "Astrenza for daily use" and "Any iOS Device" as the destination, then Product > Archive.
2. In the Organizer, which opens by itself, pick the archive and Distribute App.

Xcode raises the build number at the upload, so nobody changes it in the project. The version people see is
`MARKETING_VERSION` in the project: a new one starts a new row of builds.

```sh
make lint    # SwiftLint and swift-format, both strict
make build   # build the app for the iOS simulator
make test    # package tests on macOS, then app tests on the simulator
make format  # apply swift-format and SwiftLint autocorrect
```

The simulator defaults to `platform=iOS Simulator,name=iPhone 17,OS=27.3`. Override it with
`DESTINATION`, for example:

```sh
make test DESTINATION='platform=iOS Simulator,name=iPhone Air,OS=27.3'
```

## Timeline row stability

An in-process probe checks that the post being read does not move, and compares the app's list with the ones that were
not chosen ([decision 0001](docs/decisions/0001-timeline-row-stability-spike.md)). Launching a Debug build with
`-TimelineSpike YES` shows its harness instead of the app; see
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

CI runs only deterministic checks, including a frame-stepped simulation of the timeline container
(`AstrenzaTests/Timeline/Simulation`). The live probe depends on frame timing and runs locally, for pull requests that
change how the timeline places rows:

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
| `scripts/` | Developer scripts (timeline probe and gate, release check, CI) |
| `Packages/AstrenzaKit/` | Local Swift package: the pure cores and the shells around them (`AGENTS.md` lists them) |
| `docs/` | What the app does (`spec.md`), pitfalls, localisation and design decisions |

## License

[MIT](LICENSE) © 2026 ikuradon
