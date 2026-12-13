import AstrenzaCore
import NostrKit
import RelayCore

// Retention, serialized with paging: it waits until no range pages, and no range starts while it runs.
extension SyncMachine {
  mutating func requestRetention(_ output: inout [SyncCommand]) {
    guard retention == .idle else { return }
    retention = .pending
    startRetentionIfIdle(&output)
  }

  mutating func startRetentionIfIdle(_ output: inout [SyncCommand]) {
    guard retention == .pending, ranges.isEmpty else { return }
    retention = .running
    output.append(.runRetention)
  }

  mutating func retentionFinished(
    _ shapes: [String], _ snapshot: CoverageSnapshot, _ output: inout [SyncCommand]
  ) {
    guard retention == .running else { return }
    retention = .idle
    coverage = snapshot
    // The coverage read back holds every write that succeeded; a piece whose write failed stays unrecorded.
    unconfirmedLive = []
    unconfirmedPaged = []
    // Retention may have evicted events of a running piece, and coverage never claims evicted events.
    for relay in relays.keys.sorted() { voidPiece(relay) }
    for shape in shapes { output.append(.report(.undecodableCoverageShape(shape))) }
    let waiting = held
    held = []
    for range in waiting { startRange(range, &output) }
    pumpResume(&output)
    // Pages up to a stream that could not start while retention ran (`canPage`) start now.
    for relay in relays.keys.sorted() { pageUpToLive(relay, &output) }
  }
}
