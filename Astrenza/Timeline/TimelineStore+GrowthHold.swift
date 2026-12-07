import TimelineSpikeKit

/// The momentum hold's side of the store (`TimelineStore.tick(now:)`): holding and releasing every change
/// that resizes a row (growth resolves, growth and expand mutations).
extension TimelineStore {
  /// Items the list holds right now.
  var heldGrowthCount: Int { heldGrowth.count }

  /// Numbers of the items the list holds right now (`GrowthHoldLog.Item.item`).
  var heldItems: [Int] { heldGrowth.map(\.item) }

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

  /// Held items the list releases in this tick, logged as one release: all of them when its momentum ended,
  /// or when the list that held them is gone (torn down, or replaced by another list on this store); the
  /// per-frame mutant re-asks for every item. The list is polled once per tick in any case.
  func releaseHeldGrowth(_ hold: (any TimelineGrowthHold)?, now: Double) -> [HeldGrowth] {
    let polled = hold?.pollMomentum()
    let reason: GrowthHoldRelease?
    var released: [HeldGrowth] = []
    if let hold, heldGrowth.isEmpty || heldGeneration == holdGeneration {
      reason = polled
      if reason != nil {
        released = heldGrowth
        heldGrowth.removeAll()
      } else if hold.releasesPerFrame {
        released = heldGrowth.filter { !hold.holds($0.rowID) }
        heldGrowth.removeAll { !hold.holds($0.rowID) }
      }
    } else {
      // The list that held these items went away: nothing holds them any more.
      reason = .detached
      released = heldGrowth
      heldGrowth.removeAll()
    }
    guard !released.isEmpty else { return [] }
    let release = GrowthHoldLog.Release(
      time: now, reason: reason ?? .perFrame, items: released.map(\.item), rowIDs: released.map(\.rowID),
      state: hold?.scrollState ?? .atRest, requests: released.compactMap(\.request))
    holdLog.record(release)
    onHoldRelease?(release)
    return released
  }

  /// Moves `work` to the held list under the current hold; returns its item number.
  func holdGrowth(_ work: HeldGrowth.Work) {
    let item = holdLog.recordHeld(work, time: currentTime)
    heldGrowth.append(HeldGrowth(item: item, work: work))
    heldGeneration = holdGeneration
  }
}

extension TimelineMutation {
  /// The row whose height this mutation changes (growth, expand). Inserts, gap loads and mute resize no row:
  /// mute dims rows in place, and inserts move rows without changing their heights.
  var resizedRow: TimelineRowID? {
    switch self {
    case .growth(let id, _), .expand(let id): id
    case .insertAtTop, .loadGap, .muteAuthor: nil
    }
  }
}

/// The list's momentum hold (plan 4.5 c): while the list decelerates after a fling, no row changes height.
/// Implemented by the list; the store asks it once per tick (`pollMomentum()`) and then for every change
/// that would resize a row (`holds(_:)`).
@MainActor
protocol TimelineGrowthHold: AnyObject {
  /// Called once at the start of every store tick, before any `holds(_:)`. Returns why the momentum
  /// ended in this tick (everything held is then released in this tick), or `nil`.
  func pollMomentum() -> GrowthHoldRelease?
  /// Whether a change resizing `id` must wait now. A row held once stays held until the momentum ends.
  func holds(_ id: TimelineRowID) -> Bool
  /// Probe sensitivity mutant only: the store re-asks `holds(_:)` for held growth every tick and applies
  /// what is no longer held (per-frame release).
  var releasesPerFrame: Bool { get }
  /// The list's scroll state now (recorded with every release).
  var scrollState: GrowthHoldScrollState { get }
}

extension TimelineGrowthHold {
  /// The list is decelerating with no finger on it: a release now is a release mid-momentum.
  var isDecelerating: Bool { scrollState.isCoasting }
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

/// Hold and release events of a store. Counts are per held item (a scheduled growth resolve or a resizing
/// mutation of one row), so background resolves count like tagged mutations. Every item has a number, and
/// every release lists the items it applied.
struct GrowthHoldLog: Sendable, Equatable {
  /// One held change.
  struct Item: Sendable, Equatable {
    /// Number of the item in this store (from 1).
    let item: Int
    let rowID: TimelineRowID
    let kind: GrowthHoldItemKind
    /// Announced growth in points (`nil` for expand).
    let points: Double?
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
  mutating func recordHeld(_ work: HeldGrowth.Work, time: Double) -> Int {
    let item = Item(
      item: items.count + 1, rowID: work.rowID, kind: work.kind, points: work.points, request: work.request,
      time: time)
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
}

/// A change the list holds, with its item number in the store's hold log.
struct HeldGrowth {
  enum Work {
    case resolve(ScheduledResolve)
    case mutation(TimelineMutation, request: Int?)

    var rowID: TimelineRowID {
      switch self {
      case .resolve(let resolve): resolve.rowID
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
      case .mutation: .growth
      }
    }

    var points: Double? {
      switch self {
      case .resolve(let resolve): resolve.effect.expectedHeightDelta
      case .mutation(.growth(_, let points), _): points
      case .mutation: nil
      }
    }
  }

  let item: Int
  let work: Work

  var rowID: TimelineRowID { work.rowID }
  var request: Int? { work.request }

  var isResolve: Bool {
    if case .resolve = work { return true }
    return false
  }
}
