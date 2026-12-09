// The debug timeline harness (decision 0002, M2b-6b): the world loop and its test support for the real-data timeline
// workload in the app's unit test simulation. Only the unit test bundle links it, never the app target, and the Release
// app holds no trace of these modules (`make check-release-symbols`). This file only re-exports, unconditionally; the
// code-bearing sources of the modules compile only under `DEBUG`.
@_exported import AstrenzaCore
@_exported import FakeRelay
@_exported import NostrTestSupport
@_exported import RelayWorld
