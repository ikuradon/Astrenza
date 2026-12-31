import TimelineRows

/// The list's momentum hold (plan 4.5 c, decision 0002 "Hold"): while the list decelerates after a fling, while a
/// finger pulls it down past its top, and while a refresh's band closes there, no row changes height and no row is
/// inserted or removed.
/// Implemented by the list; the store asks it once per tick (`pollMomentum()`) and then for every change that would
/// resize a row (`holds(_:)`) or insert or remove rows (`holdsStructure()`).
@MainActor
public protocol TimelineGrowthHold: AnyObject {
  /// Called once at the start of every store tick, before any `holds(_:)`. Returns why the hold (a momentum,
  /// a pull or a closing refresh band) ended in this tick (everything held is then released in this tick), or `nil`.
  func pollMomentum() -> GrowthHoldRelease?
  /// Whether a change resizing `id` must wait now. A row held once stays held until the hold ends.
  func holds(_ id: TimelineRowID) -> Bool
  /// Whether a top insert or a gap load must wait now (until the hold ends).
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
  /// The rows the resolvers serve now (decision 0002, "Resolvers"): in a glide those where the list will stop. Nil
  /// without a list geometry, and in a glide that nobody knows the end of.
  func resolveWindow() -> TimelineResolveWindow?
  /// How far below the visible area `row` starts, in heights of that area (0 or less: it shows, or lies above); nil
  /// without a list geometry or the row.
  func screens(to row: TimelineRowID) -> Double?
  /// The list rests at its top and scrolls to every post that comes in there (decision 0002, "Following").
  var isFollowing: Bool { get }
  /// Nothing moves the list, and it waits for nothing its polls would end: the frames may rest (`FrameRest`).
  var isAtRest: Bool { get }
}

/// The rows the resolvers serve: the visible rows from the top, then the rows near them, nearest the visible rows first
/// (plan 4.5 c, prefetch).
public struct TimelineResolveWindow: Equatable, Sendable {
  var visible: [TimelineRowID]
  var ahead: [TimelineRowID]

  public init(visible: [TimelineRowID], ahead: [TimelineRowID]) {
    self.visible = visible
    self.ahead = ahead
  }
}

extension TimelineGrowthHold {
  /// A hold without a list geometry (test fakes): every position is off screen.
  func isOnScreen(_ position: TimelineLatePosition) -> Bool { false }

  /// A hold without a list (test fakes) has no deceleration to end.
  func stopMomentum() {}

  /// A hold without a list geometry (test fakes) shows no rows.
  func resolveWindow() -> TimelineResolveWindow? { nil }

  /// A hold without a list geometry (test fakes) is never near a row.
  func screens(to row: TimelineRowID) -> Double? { nil }
  /// A hold without a list (test fakes) follows nothing.
  public var isFollowing: Bool { false }

  /// A hold without a list (test fakes) has only its scroll state to say so.
  public var isAtRest: Bool { scrollState == .atRest }

  /// The list is decelerating with no finger on it: a release now is a release mid-momentum.
  public var isDecelerating: Bool { scrollState.isCoasting }

  /// The per-frame mutant's re-ask for a held item: its row for a resize, the structure hold for an insert.
  func stillHolds<Work>(_ item: TimelineHeldItem<Work>) -> Bool {
    item.changesStructure ? holdsStructure() : holds(item.rowID)
  }
}

/// Whether the list decelerates and whether a finger is on it.
public struct GrowthHoldScrollState: Sendable, Equatable, Codable {
  public internal(set) var decelerating = false
  public internal(set) var tracking = false

  public init(decelerating: Bool = false, tracking: Bool = false) {
    self.decelerating = decelerating
    self.tracking = tracking
  }

  public static let atRest = GrowthHoldScrollState()

  /// Decelerating with no finger on it (a momentum).
  var isCoasting: Bool { decelerating && !tracking }
}

/// Why held growth was released.
public enum GrowthHoldRelease: String, Codable, Sendable {
  /// The list stopped decelerating, or the return to the list's top after a pull or a refresh is over.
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
public struct GrowthHoldLog: Sendable, Equatable {
  /// One held change.
  public struct Item: Sendable, Equatable {
    /// Number of the item in this store (from 1).
    public let item: Int
    public let rowID: TimelineRowID
    public let kind: GrowthHoldItemKind
    /// Announced growth in points (`nil` for expand, top insert and gap load).
    public let points: Double?
    /// Rows a top insert or gap load inserts (`nil` for the others).
    public let count: Int?
    /// The tagged request of a mutation.
    public let request: Int?
    /// Store tick in which it was held.
    let time: Double
  }

  public struct Release: Sendable, Equatable {
    /// Store tick of the release; the batch built in that tick (`TimelineApplyBatch.time`) applies the items.
    public let time: Double
    public let reason: GrowthHoldRelease
    /// Numbers of the items released, in hold order, and their rows.
    public let items: [Int]
    public let rowIDs: [TimelineRowID]
    /// The list's scroll state when it released them.
    public let state: GrowthHoldScrollState
    /// Tagged mutation requests among the released items.
    public let requests: [Int]

    var count: Int { items.count }
    var whileDecelerating: Bool { state.isCoasting }
  }

  public private(set) var items: [Item] = []
  public private(set) var releases: [Release] = []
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
public enum GrowthHoldItemKind: String, Sendable, Codable {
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
