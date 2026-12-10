// The debug timeline harness (decision 0002, M2b-6b): the world loop and its test support for the real-data timeline
// workload in the app's unit test simulation, and the recorder of the replay traces of the local gate's real-data mode.
// Only the test bundles (`AstrenzaTests`, `AstrenzaUITests`) link this product; the app target does not.
// `make check-release-symbols` searches the Release app bundle and the app's link file lists for the four module names
// (`NostrTestSupport`, `FakeRelay`, `RelayWorld`, `DebugTimelineWorld`) and fails closed when it cannot inspect them in
// full; a pass means it finds no artifact that names the four modules.
// This file only re-exports, unconditionally; the code-bearing sources of the modules compile only under `DEBUG`.
@_exported import AstrenzaCore
@_exported import FakeRelay
@_exported import NostrTestSupport
@_exported import RelayWorld
