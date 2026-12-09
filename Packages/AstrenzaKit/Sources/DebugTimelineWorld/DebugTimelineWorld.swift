// The debug timeline harness (decision 0002, M2b-6b): the world loop and its test support for the real-data timeline
// workload, in the app's debug builds only. Every use in the app is under `#if DEBUG`; a Release build holds none of
// these modules' symbols (`make check-release-symbols`).
@_exported import AstrenzaCore
@_exported import FakeRelay
@_exported import NostrTestSupport
@_exported import RelayWorld
