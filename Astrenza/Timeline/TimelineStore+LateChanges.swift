import TimelineSpikeKit

/// Rule R11 (decision 0002) on the source side, the one owner of the waiting changes (like the growth hold): a
/// late insert or removal whose position is off screen applies at once, compensated by the list like any batch;
/// one whose position is on screen (asked of the list, `TimelineGrowthHold.isOnScreen(_:)`), including between a
/// partly visible top row and the anchor, waits until that position is off screen or the user asks to see what
/// waits (`showWaitingChanges()`: the new and waiting posts pill's tap, pull-to-refresh). No visible post moves
/// without a user action.
///
/// Hold interplay (decision 0002 "Hold"): while the list decelerates every late change waits, off screen too; in
/// the first tick after the momentum ends the ones then off screen apply in that tick's batch, with what the
/// momentum held, and the ones on screen keep waiting. A store without a list applies them at once (a relaunch
/// shows everything that was held). A change whose row is gone meanwhile is dropped.
extension TimelineStore {
  /// The user asks to see every waiting late change (indicator tap, pull-to-refresh): they apply in the next tick
  /// whose batch is not held by a momentum, compensated so the post being read does not move.
  func showWaitingChanges() {
    showsWaitingRequested = true
  }

  /// Pull-to-refresh: shows what waits (the synthetic source fetches nothing).
  func refresh() {
    showWaitingChanges()
  }

  /// Queues a late change in arrival order; it is first judged in the same tick.
  func waitLate(_ mutation: TimelineMutation, request: Int?) {
    guard let position = mutation.latePosition else { return }
    waitingLate.append(WaitingLateChange(mutation: mutation, request: request, position: position))
    lateLog.queued(request: request, position: position, time: currentTime)
    updateWaitingLateCount()
  }

  /// The late changes that apply in this tick, in arrival order: during a momentum none; else every one whose
  /// position is off screen, all of them when the user asked to see them, all of them without a list. One whose
  /// row does not exist yet while a top insert or gap load is queued, held or applying in this tick
  /// (`structurePending`) keeps waiting, unjudged: that batch may create its row (a removal of a post a held
  /// insert brings). It is judged after that batch, and dropped only then if its row is still missing.
  func releaseLateChanges(now: Double, structurePending: Bool = false) -> [(mutation: TimelineMutation, request: Int?)]
  {
    guard !waitingLate.isEmpty else {
      showsWaitingRequested = false
      return []
    }
    let hold = growthHold
    if let hold, hold.holdsStructure() { return [] }
    let shown = showsWaitingRequested
    showsWaitingRequested = false
    var released: [(mutation: TimelineMutation, request: Int?)] = []
    var waiting: [WaitingLateChange] = []
    for change in waitingLate {
      guard change.position.rowID.map({ index(of: $0) != nil }) ?? true else {
        if structurePending {
          waiting.append(change)
        } else {
          lateLog.ended(request: change.request, reason: .dropped, time: now)
        }
        continue
      }
      let onScreen = hold?.isOnScreen(change.position) ?? false
      if onScreen && !shown {
        lateLog.waited(request: change.request)
        waiting.append(change)
        continue
      }
      let reason: LateChangeLog.Reason = hold == nil ? .noList : onScreen ? .shownByUser : .offScreen
      lateLog.ended(request: change.request, reason: reason, time: now)
      released.append((change.mutation, change.request))
    }
    waitingLate = waiting
    updateWaitingLateCount()
    return released
  }

  /// Row `removed` leaves the list (a late removal, a gap load): late inserts below it, waiting or released in
  /// this tick and not applied yet, move below the nearest surviving row above it (`replacement`), or above the
  /// first row when there is none, so they still apply when shown instead of being lost.
  func retargetLateInserts(below removed: TimelineRowID, to replacement: TimelineRowID?) {
    lateRetargets[removed] = .some(replacement)
    waitingLate = waitingLate.map { change in
      guard case .insertLate(let after, let count) = change.mutation, after == removed else { return change }
      let mutation = TimelineMutation.insertLate(after: replacement, count: count)
      return WaitingLateChange(mutation: mutation, request: change.request, position: mutation.latePosition ?? .top)
    }
  }

  /// Where an insert below `id` goes in this tick: `id`, or where its row's removal retargeted it.
  func resolvedLateTarget(_ id: TimelineRowID?) -> TimelineRowID? {
    var current = id
    while let row = current, let next = lateRetargets[row] { current = next }
    return current
  }

  /// A late change whose row is gone when it would apply: logged as dropped.
  func lateDropped(_ request: Int?) -> Bool {
    lateLog.ended(request: request, reason: .dropped, time: currentTime)
    return false
  }

  private func updateWaitingLateCount() {
    let count = waitingLate.reduce(0) { $0 + ($1.mutation.insertedCount ?? 1) }
    if waitingLateCount != count { waitingLateCount = count }
  }
}

/// A late insert or removal waiting under rule R11.
struct WaitingLateChange {
  let mutation: TimelineMutation
  let request: Int?
  let position: TimelineLatePosition
}

/// What happened to each tagged late change: when it arrived, whether it ever waited on screen, and how it ended.
struct LateChangeLog: Sendable, Equatable {
  enum Reason: String, Sendable, Codable {
    /// Its position was off screen (at once, or after it left the screen).
    case offScreen
    /// The user asked to see it (indicator tap, pull-to-refresh) while its position was on screen.
    case shownByUser
    /// No list was attached (a relaunch replay).
    case noList
    /// Its row was gone.
    case dropped
  }

  struct Entry: Sendable, Equatable {
    let request: Int
    let position: TimelineLatePosition
    let queuedAt: Double
    /// Judged on screen at least once (it waited under R11).
    var waitedOnScreen = false
    var endedAt: Double?
    var reason: Reason?
  }

  private(set) var entries: [Entry] = []

  func entry(_ request: Int) -> Entry? { entries.first { $0.request == request } }

  mutating func queued(request: Int?, position: TimelineLatePosition, time: Double) {
    guard let request else { return }
    entries.append(Entry(request: request, position: position, queuedAt: time))
  }

  mutating func waited(request: Int?) {
    guard let index = entries.firstIndex(where: { $0.request == request }) else { return }
    entries[index].waitedOnScreen = true
  }

  mutating func ended(request: Int?, reason: Reason, time: Double) {
    guard let index = entries.firstIndex(where: { $0.request == request }) else { return }
    entries[index].endedAt = time
    entries[index].reason = reason
  }
}
