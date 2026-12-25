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
    case .retentionFinished(let shapes, let snapshot, let through):
      retentionFinished(shapes, snapshot, through: through, &output)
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
    _ shapes: [String], _ snapshot: CoverageSnapshot, through: Int64?, _ output: inout [SyncCommand]
  ) {
    guard retention == .running else { return }
    retention = .idle
    // The coverage read back holds every write that succeeded; a piece whose write failed stays unrecorded.
    recorder.retained(snapshot)
    if let through { startGaps(after: through) }
    // Coverage never claims evicted events: a running piece that may have lost some is dropped. One that starts above
    // them goes on, or a clean-up would leave a hole at every stream.
    for relay in relays.keys.sorted() {
      if let through, let start = relays[relay]?.pieceStart, start > through { continue }
      voidPiece(relay)
    }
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

extension SyncMachine {
  /// What was deleted is history, and no gap: every author's gaps start above it (`gapLowerBounds`,
  /// `ownGapLowerBounds`), as they will when the coverage is loaded at the next launch. A hole that goes on above it is
  /// a gap still.
  private mutating func startGaps(after through: Int64) {
    guard through > .min else { return }
    storedCoverage.cut(through: through)
    guard let from = shownFrom else { return }
    shownFrom = min(windowStart, max(from, through + 1))
  }
}

enum RetentionPhase: Hashable, Sendable {
  case idle
  /// Asked for; waits until no range is paging.
  case pending
  case running
}
