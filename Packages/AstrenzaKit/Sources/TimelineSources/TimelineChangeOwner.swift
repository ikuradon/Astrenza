import NostrKit
import Observation
import TimelineRows

/// A change the list's momentum hold can hold (decision 0002 "Hold"): a resize of a row, a top insert or a gap load.
/// Each source has its own work type; `TimelineChangeOwner` holds and releases it.
public protocol TimelineHeldWork {
  /// The resized row, the gap row of a gap load, or the empty id of a top insert.
  var rowID: TimelineRowID { get }
  /// The tagged request of a mutation.
  var request: Int? { get }
  var kind: GrowthHoldItemKind { get }
  /// Rows a top insert or gap load inserts (`nil` for the others).
  var count: Int? { get }
  /// Announced growth in points (`nil` when not known up front).
  var points: Double? { get }
  /// A top insert or gap load (held by `TimelineGrowthHold.holdsStructure()`).
  var changesStructure: Bool { get }
  /// A resolve rather than a mutation (counted as pending resolve work).
  var isResolve: Bool { get }
}

/// A late insert or removal (decision 0002, R11), the change type of one source.
public protocol TimelineLateChange {
  /// Where it lands; never `nil` for a change queued as late.
  var latePosition: TimelineLatePosition? { get }
  /// Rows it inserts (`nil` for a removal).
  var insertedCount: Int? { get }
  /// The same insert moved below `replacement` (above the first row when `nil`) when it was an insert below
  /// `removed`; `nil` when it was not.
  func retargeted(below removed: TimelineRowID, to replacement: TimelineRowID?) -> Self?
}

/// A held change with its item number in the owner's hold log.
public struct TimelineHeldItem<Work: TimelineHeldWork> {
  public let item: Int
  public let work: Work

  var rowID: TimelineRowID { work.rowID }
  var request: Int? { work.request }
  public var isResolve: Bool { work.isResolve }
  /// A held top insert or gap load.
  var changesStructure: Bool { work.changesStructure }
}

/// A late insert or removal waiting under rule R11.
public struct WaitingLateChange<Change: TimelineLateChange> {
  let change: Change
  let request: Int?
  let position: TimelineLatePosition
}

/// Who wrote a row, for the new posts pill's avatars: the synthetic generator's author number, or a real author's
/// public key.
public enum TimelineAuthorIdentity: Hashable, Sendable {
  case synthetic(Int)
  case publicKey(PublicKey)

  /// The most authors of new posts the pill shows (`TimelinePendingPill`) and the change owner keeps.
  public static let maximumNewPostAuthors = 3
}

/// The one owner of a source's waiting work (decision 0002: "held late inserts and removals have one owner on the
/// source side, which asks the list for positions, like the growth hold"): the momentum hold's held changes, the late
/// inserts and removals waiting under rule R11, and the "N new" count with its authors. A source keeps one and calls
/// it from its tick; the rules live here, so every source applies them the same way.
///
/// Momentum hold (plan 4.5 c, decision 0002 "Hold"): what the list holds (`TimelineGrowthHold.holds(_:)`,
/// `holdsStructure()`) waits here and is released, in hold order and logged as one release, in the first tick after
/// the momentum ends, when the list that held it went away, or (the per-frame mutant) when the list no longer holds it.
///
/// Rule R11: a late insert or removal whose position is off screen applies at once; one whose position is on screen,
/// including between a partly visible top row and the anchor, waits until it is off screen or the user asks to see
/// what waits (`showWaitingChanges()`: the pill's tap, pull-to-refresh). While the list decelerates every late change
/// waits; without a list they apply at once. A change whose row is gone is dropped, unless a top insert or gap load
/// that may create its row is still pending (it is judged after that batch).
@MainActor @Observable
public final class TimelineChangeOwner<Work: TimelineHeldWork, Late: TimelineLateChange> {
  // MARK: Momentum hold

  /// Changes the list holds, in the order they were held.
  @ObservationIgnored public private(set) var held: [TimelineHeldItem<Work>] = []
  /// Hold and release events since the owner was created.
  @ObservationIgnored public private(set) var holdLog = GrowthHoldLog()
  /// Called inside the tick that releases held changes, before the batch reaches the apply observers.
  @ObservationIgnored public var onHoldRelease: (@MainActor (GrowthHoldLog.Release) -> Void)?
  /// Counts the lists the source was given (`holdChanged()`); `heldGeneration` is the one the held items were held
  /// under. Items held by a list that another list replaced are released (`detached`), not left to the new list.
  @ObservationIgnored private var holdGeneration = 0
  @ObservationIgnored private var heldGeneration = 0

  // MARK: Rule R11

  /// Late changes waiting for their position to leave the screen, in arrival order.
  @ObservationIgnored public private(set) var waitingLate: [WaitingLateChange<Late>] = []
  /// The user asked to see what waits (indicator tap, pull-to-refresh), and the tick that shows it has not run yet.
  @ObservationIgnored public private(set) var showsWaitingRequested = false
  @ObservationIgnored public private(set) var lateLog = LateChangeLog()
  /// Rows removed in this tick and where late inserts below them moved (`retargetLateInserts`).
  @ObservationIgnored private var lateRetargets: [TimelineRowID: TimelineRowID?] = [:]
  /// Rows that waiting late changes would insert or remove ("N waiting").
  public private(set) var waitingLateCount = 0

  // MARK: New posts

  /// Posts inserted above the reading position and not acknowledged ("N new"): counted when they arrive, held or not.
  public private(set) var newPostsCount = 0
  /// Authors of the shown new posts, newest first, each once, at most `TimelineAuthorIdentity.maximumNewPostAuthors`.
  public private(set) var newPostAuthors: [TimelineAuthorIdentity] = []

  public init() {}

  // MARK: Tick

  /// The start of every source tick.
  public func beginTick() {
    lateRetargets.removeAll()
  }

  // MARK: Momentum hold

  /// The source was given another list (or none).
  public func holdChanged() {
    holdGeneration += 1
  }

  /// Items held right now.
  public var heldCount: Int { held.count }

  /// A held top insert or gap load.
  public var holdsStructure: Bool { held.contains { $0.changesStructure } }

  /// Moves `work` to the held list under the current hold, logged at `time`.
  public func hold(_ work: Work, time: Double) {
    let item = holdLog.recordHeld(work, time: time)
    held.append(TimelineHeldItem(item: item, work: work))
    heldGeneration = holdGeneration
  }

  /// Held items the list releases in this tick, logged as one release: all of them when its momentum ended, or when
  /// the list that held them is gone (torn down, or replaced by another list on this source); the per-frame mutant
  /// re-asks for every item. The list is polled once per tick in any case.
  public func releaseHeld(_ hold: (any TimelineGrowthHold)?, now: Double) -> [TimelineHeldItem<Work>] {
    let polled = hold?.pollMomentum()
    let reason: GrowthHoldRelease?
    var released: [TimelineHeldItem<Work>] = []
    if let hold, held.isEmpty || heldGeneration == holdGeneration {
      reason = polled
      if reason != nil {
        released = held
        held.removeAll()
      } else if hold.releasesPerFrame {
        released = held.filter { !hold.stillHolds($0) }
        held.removeAll { !hold.stillHolds($0) }
      }
    } else {
      // The list that held these items went away: nothing holds them any more.
      reason = .detached
      released = held
      held.removeAll()
    }
    guard !released.isEmpty else { return [] }
    let release = GrowthHoldLog.Release(
      time: now, reason: reason ?? .perFrame, items: released.map(\.item), rowIDs: released.map(\.rowID),
      state: hold?.scrollState ?? .atRest, requests: released.compactMap(\.request))
    holdLog.record(release)
    onHoldRelease?(release)
    return released
  }

  // MARK: Rule R11

  /// The user asks to see every waiting late change (indicator tap, pull-to-refresh): they apply in the next tick
  /// whose batch is not held by a momentum, compensated so the post being read does not move.
  public func showWaitingChanges() {
    showsWaitingRequested = true
  }

  /// Queues a late change in arrival order; it is first judged in the same tick.
  public func waitLate(_ change: Late, request: Int?, time: Double) {
    guard let position = change.latePosition else { return }
    waitingLate.append(WaitingLateChange(change: change, request: request, position: position))
    lateLog.queued(request: request, position: position, time: time)
    updateWaitingLateCount()
  }

  /// The late changes that apply in this tick, in arrival order: during a momentum none; else every one whose
  /// position is off screen, all of them when the user asked to see them, all of them without a list. One whose
  /// row does not exist (`exists`) while a top insert or gap load is queued, held or applying in this tick
  /// (`structurePending`) keeps waiting, unjudged: that batch may create its row (a removal of a post a held insert
  /// brings). It is judged after that batch, and dropped only then if its row is still missing.
  public func releaseLateChanges(
    now: Double, hold: (any TimelineGrowthHold)?, structurePending: Bool, exists: (TimelineRowID) -> Bool
  ) -> [(change: Late, request: Int?)] {
    guard !waitingLate.isEmpty else {
      showsWaitingRequested = false
      return []
    }
    if let hold, hold.holdsStructure() { return [] }
    let shown = showsWaitingRequested
    showsWaitingRequested = false
    var released: [(change: Late, request: Int?)] = []
    var waiting: [WaitingLateChange<Late>] = []
    for change in waitingLate {
      guard change.position.rowID.map(exists) ?? true else {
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
      released.append((change.change, change.request))
    }
    waitingLate = waiting
    updateWaitingLateCount()
    return released
  }

  /// Row `removed` leaves the list (a late removal, a gap load): late inserts below it, waiting or released in this
  /// tick and not applied yet, move below the nearest surviving row above it (`replacement`), or above the first row
  /// when there is none, so they still apply when shown instead of being lost.
  public func retargetLateInserts(below removed: TimelineRowID, to replacement: TimelineRowID?) {
    lateRetargets[removed] = .some(replacement)
    waitingLate = waitingLate.map { waiting in
      guard let change = waiting.change.retargeted(below: removed, to: replacement) else { return waiting }
      return WaitingLateChange(change: change, request: waiting.request, position: change.latePosition ?? .top)
    }
  }

  /// Where an insert below `id` goes in this tick: `id`, or where its row's removal retargeted it.
  public func resolvedLateTarget(_ id: TimelineRowID?) -> TimelineRowID? {
    var current = id
    while let row = current, let next = lateRetargets[row] { current = next }
    return current
  }

  /// A late change whose row is gone when it would apply: logged as dropped.
  public func lateDropped(_ request: Int?, time: Double) -> Bool {
    lateLog.ended(request: request, reason: .dropped, time: time)
    return false
  }

  /// Rewrites the waiting late changes (a source that learns more about what waits, for example a deletion of a post
  /// a waiting insert brings): `transform` returns the change to keep waiting, or `nil` to end it (`reason`).
  func reviseWaiting(ending reason: LateChangeLog.Reason, time: Double, _ transform: (Late) -> Late?) {
    waitingLate = waitingLate.compactMap { waiting in
      guard let change = transform(waiting.change) else {
        lateLog.ended(request: waiting.request, reason: reason, time: time)
        return nil
      }
      return WaitingLateChange(change: change, request: waiting.request, position: change.latePosition ?? .top)
    }
    updateWaitingLateCount()
  }

  private func updateWaitingLateCount() {
    let count = waitingLate.reduce(0) { $0 + ($1.change.insertedCount ?? 1) }
    if waitingLateCount != count { waitingLateCount = count }
  }

  // MARK: New posts

  /// Counts posts newer than the newest shown post when they arrive (held or not).
  public func countNewPosts(_ count: Int) {
    newPostsCount += count
  }

  /// Counted posts that will never be shown (deleted while their top insert was held).
  func uncountNewPosts(_ count: Int) {
    newPostsCount = max(0, newPostsCount - count)
  }

  /// Authors of posts just inserted above all others, newest first: they go before the ones noted earlier; each
  /// author once, at most `TimelineAuthorIdentity.maximumNewPostAuthors`.
  public func noteNewPostAuthors(_ authors: [TimelineAuthorIdentity]) {
    var seen = Set<TimelineAuthorIdentity>()
    let merged = (authors + newPostAuthors).filter { seen.insert($0).inserted }
    newPostAuthors = Array(merged.prefix(TimelineAuthorIdentity.maximumNewPostAuthors))
  }

  public func acknowledgeNewPosts() {
    newPostsCount = 0
    newPostAuthors = []
  }
}
