import TimelineSources
import TimelineSpikeKit

/// Rule R11 (decision 0002) on the synthetic source: the waiting changes live in the store's change owner
/// (`TimelineChangeOwner`), which judges them against the list (`TimelineGrowthHold.isOnScreen(_:)`). A store without
/// a list applies them at once (a relaunch shows everything that was held). A change whose row is gone is dropped.
extension TimelineStore {
  /// Late inserts and removals waiting under rule R11, in arrival order.
  var waitingLate: [WaitingLateChange<TimelineMutation>] { changes.waitingLate }

  /// What happened to each tagged late change.
  var lateLog: LateChangeLog { changes.lateLog }

  /// Rows that late inserts and removals waiting under rule R11 would insert or remove ("N waiting").
  var waitingLateCount: Int { changes.waitingLateCount }

  /// The user asks to see every waiting late change (indicator tap, pull-to-refresh): they apply in the next tick
  /// whose batch is not held by a momentum, compensated so the post being read does not move.
  func showWaitingChanges() {
    changes.showWaitingChanges()
  }

  var showsWaitingRequested: Bool { changes.showsWaitingRequested }

  var hasUnappliedChanges: Bool { hasQueuedMutations || changes.holdsStructure }

  /// Pull-to-refresh: shows what waits (the synthetic source fetches nothing; `isRefreshing` stays false unless a test
  /// stands in for a running fetch).
  func refresh() {
    showWaitingChanges()
  }

  /// Queues a late change in arrival order; it is first judged in the same tick.
  func waitLate(_ mutation: TimelineMutation, request: Int?) {
    changes.waitLate(mutation, request: request, time: currentTime)
  }

  /// The late changes that apply in this tick (`TimelineChangeOwner.releaseLateChanges`).
  func releaseLateChanges(now: Double, structurePending: Bool = false) -> [(mutation: TimelineMutation, request: Int?)]
  {
    changes.releaseLateChanges(now: now, hold: growthHold, structurePending: structurePending) { index(of: $0) != nil }
      .map { ($0.change, $0.request) }
  }

  /// Row `removed` leaves the list: late inserts below it move below `replacement`.
  func retargetLateInserts(below removed: TimelineRowID, to replacement: TimelineRowID?) {
    changes.retargetLateInserts(below: removed, to: replacement)
  }

  /// Where an insert below `id` goes in this tick: `id`, or where its row's removal retargeted it.
  func resolvedLateTarget(_ id: TimelineRowID?) -> TimelineRowID? {
    changes.resolvedLateTarget(id)
  }

  /// A late change whose row is gone when it would apply: logged as dropped.
  func lateDropped(_ request: Int?) -> Bool {
    changes.lateDropped(request, time: currentTime)
  }
}

extension TimelineMutation: TimelineLateChange {
  func retargeted(below removed: TimelineRowID, to replacement: TimelineRowID?) -> TimelineMutation? {
    guard case .insertLate(let after, let count) = self, after == removed else { return nil }
    return .insertLate(after: replacement, count: count)
  }
}
