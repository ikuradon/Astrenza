import AstrenzaCore
import NostrKit
import RelayCore

// Retention, serialized with paging: it waits until no range pages, and no range starts while it runs.
extension SyncMachine {
  /// What the shell reports from the store: coverage writes, withdrawals and retention.
  mutating func storeInput(_ input: SyncInput, _ output: inout [SyncCommand]) {
    switch input {
    case .coverageRecorded(let interval): recorder.confirm(interval)
    case .withdrawCoverage(let interval): recorder.withdraw(interval, &output)
    case .requestRetention: requestRetention(&output)
    case .retentionFinished(let shapes, let snapshot): retentionFinished(shapes, snapshot, &output)
    default: break
    }
  }

  mutating func requestRetention(_ output: inout [SyncCommand]) {
    guard retention == .idle else { return }
    retention = .pending
    startRetentionIfIdle(&output)
  }

  mutating func startRetentionIfIdle(_ output: inout [SyncCommand]) {
    guard retention == .pending, ranges.isEmpty else { return }
    #if DEBUG
      let queriesPage = !queries.ranges.isEmpty && coverageMutant != .retentionIgnoresQueries
    #else
      let queriesPage = !queries.ranges.isEmpty
    #endif
    guard !queriesPage else { return }
    retention = .running
    output.append(.runRetention)
  }

  mutating func retentionFinished(
    _ shapes: [String], _ snapshot: CoverageSnapshot, _ output: inout [SyncCommand]
  ) {
    guard retention == .running else { return }
    retention = .idle
    // The coverage read back holds every write that succeeded; a piece whose write failed stays unrecorded.
    recorder.retained(snapshot)
    // Retention may have evicted events of a running piece, and coverage never claims evicted events.
    for relay in relays.keys.sorted() { voidPiece(relay) }
    for shape in shapes { output.append(.report(.undecodableCoverageShape(shape))) }
    let waiting = held
    held = []
    for range in waiting { startPlanned(range, &output) }
    startHeldQueryRanges(&output)
    pumpResume(&output)
    // Pages up to a stream that could not start while retention ran (`canPage`) start now.
    for relay in relays.keys.sorted() { pageUpToLive(relay, &output) }
  }
}

enum RetentionPhase: Hashable, Sendable {
  case idle
  /// Asked for; waits until no range is paging.
  case pending
  case running
}
