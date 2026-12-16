import TimelineSources
import TimelineSpikeKit

/// The momentum hold's side of the store (`TimelineStore.tick(now:)`): what the list holds waits in the store's
/// change owner (`TimelineChangeOwner`): growth resolves, growth and expand mutations, top inserts and gap loads.
extension TimelineStore {
  /// Items the list holds right now.
  var heldGrowthCount: Int { changes.heldCount }

  /// Numbers of the items the list holds right now (`GrowthHoldLog.Item.item`).
  var heldItems: [Int] { changes.held.map(\.item) }

  /// Hold and release events since the store was created (counts are per row and growth item).
  var holdLog: GrowthHoldLog { changes.holdLog }

  /// Called inside the tick that releases held growth, before the batch reaches the apply observers.
  var onHoldRelease: (@MainActor (GrowthHoldLog.Release) -> Void)? {
    get { changes.onHoldRelease }
    set { changes.onHoldRelease = newValue }
  }

  func split(_ items: [HeldGrowth]) -> ([ScheduledResolve], [(mutation: TimelineMutation, request: Int?)]) {
    var resolves: [ScheduledResolve] = []
    var mutations: [(mutation: TimelineMutation, request: Int?)] = []
    for item in items {
      switch item.work {
      case .resolve(let resolve): resolves.append(resolve)
      case .mutation(let mutation, let request): mutations.append((mutation, request))
      }
    }
    return (resolves, mutations)
  }

  /// Held items the list releases in this tick (`TimelineChangeOwner.releaseHeld(_:now:)`).
  func releaseHeldGrowth(_ hold: (any TimelineGrowthHold)?, now: Double) -> [HeldGrowth] {
    changes.releaseHeld(hold, now: now)
  }

  /// Due resolves the harness gate lets through; growth the list holds moves to the held list.
  func dueResolves(now: Double) -> [ScheduledResolve] {
    #if DEBUG
      let gate = growthGate
    #else
      let gate: ((TimelineRowID) -> Bool)? = nil
    #endif
    var due: [ScheduledResolve] = []
    let offered = coalescer.tick(now: now) { !$0.effect.isGrowth || (gate?($0.rowID) ?? true) }?.items ?? []
    for resolve in offered {
      if resolve.effect.isGrowth, let hold = growthHold, hold.holds(resolve.rowID) {
        holdGrowth(.resolve(resolve))
      } else {
        due.append(resolve)
      }
    }
    return due
  }

  /// Moves `work` to the held list under the current hold.
  func holdGrowth(_ work: SyntheticHeldWork) {
    changes.hold(work, time: currentTime)
  }
}

extension TimelineMutation {
  /// The row whose height this mutation changes (growth, expand). Inserts, gap loads and mute resize no row:
  /// mute dims rows in place, and inserts move rows without changing their heights.
  var resizedRow: TimelineRowID? {
    switch self {
    case .growth(let id, _), .expand(let id): id
    case .insertAtTop, .loadGap, .muteAuthor, .insertLate, .removeLate: nil
    }
  }

  /// Inserts or removes rows (a top insert, a gap load): held during a momentum like a resize (owner decision
  /// 2026-12-07, decision 0002). Mute changes no layout and is never held. Late inserts and removals (R11) wait
  /// in their own list (`TimelineStore+LateChanges`), never in this hold.
  var changesStructure: Bool {
    switch self {
    case .insertAtTop, .loadGap: true
    case .growth, .expand, .muteAuthor, .insertLate, .removeLate: false
    }
  }

  /// Whether `hold` holds this mutation now (asked once, when the store would apply it).
  @MainActor
  func isHeld(by hold: any TimelineGrowthHold) -> Bool {
    if let id = resizedRow { return hold.holds(id) }
    return changesStructure && hold.holdsStructure()
  }

  /// Rows this mutation inserts (top insert, gap fill), `nil` for the others.
  var insertedCount: Int? {
    switch self {
    case .insertAtTop(let count), .loadGap(_, let count), .insertLate(_, let count): count
    case .growth, .expand, .muteAuthor, .removeLate: nil
    }
  }
}

/// A change of the synthetic source the list holds: a scheduled resolve or a queued mutation.
enum SyntheticHeldWork: TimelineHeldWork {
  case resolve(ScheduledResolve)
  case mutation(TimelineMutation, request: Int?)

  /// The resized row, the gap row of a gap load, or the empty id of a top insert.
  var rowID: TimelineRowID {
    switch self {
    case .resolve(let resolve): resolve.rowID
    case .mutation(.loadGap(let gapID, _), _): gapID
    case .mutation(let mutation, _): mutation.resizedRow ?? TimelineRowID("")
    }
  }

  var request: Int? {
    if case .mutation(_, let request) = self { return request }
    return nil
  }

  var kind: GrowthHoldItemKind {
    switch self {
    case .resolve: .resolve
    case .mutation(.expand, _): .expand
    case .mutation(.insertAtTop, _): .insert
    case .mutation(.loadGap, _): .gapLoad
    case .mutation: .growth
    }
  }

  var count: Int? {
    if case .mutation(let mutation, _) = self { return mutation.insertedCount }
    return nil
  }

  var points: Double? {
    switch self {
    case .resolve(let resolve): resolve.effect.expectedHeightDelta
    case .mutation(.growth(_, let points), _): points
    case .mutation: nil
    }
  }

  var isResolve: Bool {
    if case .resolve = self { return true }
    return false
  }

  /// A held top insert or gap load.
  var changesStructure: Bool {
    if case .mutation(let mutation, _) = self { return mutation.changesStructure }
    return false
  }
}

/// A change the synthetic source's list holds, with its item number in the hold log.
typealias HeldGrowth = TimelineHeldItem<SyntheticHeldWork>
