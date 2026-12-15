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

/// The list's momentum hold (plan 4.5 c, decision 0002 "Hold"): while the list decelerates after a fling, no
/// row changes height and no row is inserted or removed. Implemented by the list; the store asks it once per
/// tick (`pollMomentum()`) and then for every change that would resize a row (`holds(_:)`) or insert or
/// remove rows (`holdsStructure()`).
@MainActor
protocol TimelineGrowthHold: AnyObject {
  /// Called once at the start of every store tick, before any `holds(_:)`. Returns why the momentum
  /// ended in this tick (everything held is then released in this tick), or `nil`.
  func pollMomentum() -> GrowthHoldRelease?
  /// Whether a change resizing `id` must wait now. A row held once stays held until the momentum ends.
  func holds(_ id: TimelineRowID) -> Bool
  /// Whether a top insert or a gap load must wait now (until the momentum ends).
  func holdsStructure() -> Bool
  /// Probe sensitivity mutant only: the store re-asks `holds(_:)` for held growth every tick and applies
  /// what is no longer held (per-frame release).
  var releasesPerFrame: Bool { get }
  /// The list's scroll state now (recorded with every release).
  var scrollState: GrowthHoldScrollState { get }
  /// Rule R11 (decision 0002): whether the position of a late insert or removal is on screen now, inside the
  /// list's bounds (including the parts under translucent bars). Such a change waits; one off screen applies.
  func isOnScreen(_ position: TimelineLatePosition) -> Bool
  /// Ends a deceleration where the content is now (the user asked for a jump); the next `pollMomentum()` then reports
  /// the momentum's end.
  func stopMomentum()
  /// The rows the resolvers serve now (decision 0002, "Resolvers"); nil without a list geometry.
  func resolveWindow() -> TimelineResolveWindow?
}

/// The rows the resolvers serve: the visible rows from the top, then the rows within a few screens above and below,
/// nearest the visible rows first (plan 4.5 c, prefetch).
struct TimelineResolveWindow: Equatable, Sendable {
  var visible: [TimelineRowID]
  var ahead: [TimelineRowID]
}

extension TimelineGrowthHold {
  /// A hold without a list geometry (test fakes): every position is off screen.
  func isOnScreen(_ position: TimelineLatePosition) -> Bool { false }

  /// A hold without a list (test fakes) has no deceleration to end.
  func stopMomentum() {}

  /// A hold without a list geometry (test fakes) shows no rows.
  func resolveWindow() -> TimelineResolveWindow? { nil }

  /// The list is decelerating with no finger on it: a release now is a release mid-momentum.
  var isDecelerating: Bool { scrollState.isCoasting }

  /// The per-frame mutant's re-ask for a held item: its row for a resize, the structure hold for an insert.
  func stillHolds<Work>(_ item: TimelineHeldItem<Work>) -> Bool {
    item.changesStructure ? holdsStructure() : holds(item.rowID)
  }
}

/// Whether the list decelerates and whether a finger is on it.
struct GrowthHoldScrollState: Sendable, Equatable, Codable {
  var decelerating = false
  var tracking = false

  static let atRest = GrowthHoldScrollState()

  /// Decelerating with no finger on it (a momentum).
  var isCoasting: Bool { decelerating && !tracking }
}

/// Why held growth was released.
enum GrowthHoldRelease: String, Codable, Sendable {
  /// The list stopped decelerating.
  case stopped
  /// A touch began (the list is tracking).
  case touch
  /// Per-frame release (the `perFrameHold` mutant): the row left the hold band.
  case perFrame
  /// The list that held the items went away (torn down or replaced).
  case detached
}

/// Hold and release events of a store. Counts are per held item (a scheduled growth resolve, a resizing
/// mutation of one row, a top insert or a gap load), so background resolves count like tagged mutations. Every item has a number, and
/// every release lists the items it applied.
struct GrowthHoldLog: Sendable, Equatable {
  /// One held change.
  struct Item: Sendable, Equatable {
    /// Number of the item in this store (from 1).
    let item: Int
    let rowID: TimelineRowID
    let kind: GrowthHoldItemKind
    /// Announced growth in points (`nil` for expand, top insert and gap load).
    let points: Double?
    /// Rows a top insert or gap load inserts (`nil` for the others).
    let count: Int?
    /// The tagged request of a mutation.
    let request: Int?
    /// Store tick in which it was held.
    let time: Double
  }

  struct Release: Sendable, Equatable {
    /// Store tick of the release; the batch built in that tick (`TimelineApplyBatch.time`) applies the items.
    let time: Double
    let reason: GrowthHoldRelease
    /// Numbers of the items released, in hold order, and their rows.
    let items: [Int]
    let rowIDs: [TimelineRowID]
    /// The list's scroll state when it released them.
    let state: GrowthHoldScrollState
    /// Tagged mutation requests among the released items.
    let requests: [Int]

    var count: Int { items.count }
    var whileDecelerating: Bool { state.isCoasting }
  }

  private(set) var items: [Item] = []
  private(set) var releases: [Release] = []
  private(set) var released = 0
  private(set) var releasedWhileDecelerating = 0
  /// Tagged mutation requests that were held, and those released.
  private(set) var heldRequests: Set<Int> = []
  private(set) var releasedRequests: Set<Int> = []

  var held: Int { items.count }

  /// Records a held item; returns its number.
  mutating func recordHeld(_ work: some TimelineHeldWork, time: Double) -> Int {
    let item = Item(
      item: items.count + 1, rowID: work.rowID, kind: work.kind, points: work.points, count: work.count,
      request: work.request, time: time)
    items.append(item)
    if let request = work.request { heldRequests.insert(request) }
    return item.item
  }

  mutating func record(_ release: Release) {
    released += release.count
    if release.whileDecelerating { releasedWhileDecelerating += release.count }
    releases.append(release)
    releasedRequests.formUnion(release.requests)
  }
}

/// What a held item is.
enum GrowthHoldItemKind: String, Sendable, Codable {
  /// A scheduled growth resolve.
  case resolve
  /// A growth mutation.
  case growth
  /// An expand mutation (height not known up front).
  case expand
  /// A resolve that changes its row's layout (`HomeRowLayout`): its height is not known up front, the batch that
  /// applies it measures the row.
  case layout
  /// A top insert (its row is empty: the inserted rows exist only once it applies).
  case insert
  /// A gap load (its row is the gap row it replaces).
  case gapLoad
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
