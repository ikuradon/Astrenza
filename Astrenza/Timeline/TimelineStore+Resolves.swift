import TimelineSources
import TimelineSpikeKit

/// Scheduling the synthetic resolves of rows that appear, and what is still to resolve.
extension TimelineStore {
  /// Schedules the row's resolves relative to now. Called when a row first appears and for inserted
  /// rows. Idempotent. The schedule depends only on the seed and the row id, not on activation order.
  func activate(_ id: TimelineRowID) {
    guard resolvesEnabled, !activated.contains(id), let event = event(id) else { return }
    activated.insert(id)
    var generator = SeededGenerator(seed: seed).fork(Self.stableHash(id.rawValue))
    for resolve in ResolveScheduleBuilder.schedule(for: event, timeScale: timeScale, using: &generator) {
      coalescer.schedule(resolve, dueAt: currentTime + resolve.delay)
    }
  }

  var pendingResolveCount: Int { coalescer.pendingCount + changes.held.filter(\.isResolve).count }

  /// A top insert or gap load is applying in this tick (`structural`) or held: a late change whose row does not
  /// exist yet waits for it (`releaseLateChanges(now:structurePending:)`).
  func structurePending(_ structural: [(mutation: TimelineMutation, request: Int?)]) -> Bool {
    structural.contains { $0.mutation.changesStructure } || changes.holdsStructure
  }
}
