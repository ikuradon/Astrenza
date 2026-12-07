import TimelineSpikeKit

/// The momentum hold's side of the store (`TimelineStore.tick(now:)`): releasing and holding growth.
extension TimelineStore {
  func split(_ items: [HeldGrowth]) -> ([ScheduledResolve], [(mutation: TimelineMutation, request: Int?)]) {
    var resolves: [ScheduledResolve] = []
    var mutations: [(mutation: TimelineMutation, request: Int?)] = []
    for item in items {
      switch item {
      case .resolve(let resolve): resolves.append(resolve)
      case .mutation(let mutation, let request): mutations.append((mutation, request))
      }
    }
    return (resolves, mutations)
  }

  /// Held growth the list releases in this tick (all of it when its momentum ended; the per-frame mutant
  /// re-asks for every item), logged as one release.
  func releaseHeldGrowth(_ hold: (any TimelineGrowthHold)?, now: Double) -> [HeldGrowth] {
    let reason: GrowthHoldRelease?
    var released: [HeldGrowth] = []
    if let hold {
      reason = hold.pollMomentum()
      if reason != nil {
        released = heldGrowth
        heldGrowth.removeAll()
      } else if hold.releasesPerFrame {
        released = heldGrowth.filter { !hold.holds($0.rowID) }
        heldGrowth.removeAll { !hold.holds($0.rowID) }
      }
    } else {
      // The list went away (teardown): nothing holds the growth any more.
      reason = .detached
      released = heldGrowth
      heldGrowth.removeAll()
    }
    guard !released.isEmpty else { return [] }
    let release = GrowthHoldLog.Release(
      time: now, reason: reason ?? .perFrame, count: released.count, whileDecelerating: hold?.isDecelerating ?? false,
      requests: released.compactMap(\.request))
    holdLog.record(release)
    onHoldRelease?(release)
    return released
  }

  func holdGrowth(_ item: HeldGrowth) {
    heldGrowth.append(item)
    holdLog.recordHeld(request: item.request)
  }
}

/// The list's momentum hold (plan 4.5 c): while the list decelerates after a fling, it does not resize
/// rows near the screen. Implemented by the list; the store asks it once per tick (`pollMomentum()`) and
/// then for every growth item that would apply (`holds(_:)`).
@MainActor
protocol TimelineGrowthHold: AnyObject {
  /// Called once at the start of every store tick, before any `holds(_:)`. Returns why the momentum
  /// ended in this tick (everything held is then released in this tick), or `nil`.
  func pollMomentum() -> GrowthHoldRelease?
  /// Whether growth of `id` must wait now. A row held once stays held until the momentum ends.
  func holds(_ id: TimelineRowID) -> Bool
  /// Probe sensitivity mutant only: the store re-asks `holds(_:)` for held growth every tick and applies
  /// what is no longer held (per-frame release).
  var releasesPerFrame: Bool { get }
  /// The list is decelerating with no finger on it: a release now is a release mid-momentum.
  var isDecelerating: Bool { get }
}

/// Why held growth was released.
enum GrowthHoldRelease: String, Codable, Sendable {
  /// The list stopped decelerating.
  case stopped
  /// A touch began (the list is tracking).
  case touch
  /// Per-frame release (the `perFrameHold` mutant): the row left the hold band.
  case perFrame
  /// The list implementation went away.
  case detached
}

/// Hold and release events of a store. Counts are per growth item (a scheduled resolve or a growth
/// mutation of one row), so background resolves count like tagged mutations.
struct GrowthHoldLog: Sendable, Equatable {
  struct Release: Sendable, Equatable {
    let time: Double
    let reason: GrowthHoldRelease
    let count: Int
    let whileDecelerating: Bool
    /// Tagged mutation requests among the released items.
    let requests: [Int]
  }

  private(set) var held = 0
  private(set) var released = 0
  private(set) var releasedWhileDecelerating = 0
  private(set) var releases: [Release] = []
  /// Tagged mutation requests that were held, and those released.
  private(set) var heldRequests: Set<Int> = []
  private(set) var releasedRequests: Set<Int> = []

  mutating func recordHeld(request: Int?) {
    held += 1
    if let request { heldRequests.insert(request) }
  }

  mutating func record(_ release: Release) {
    released += release.count
    if release.whileDecelerating { releasedWhileDecelerating += release.count }
    releases.append(release)
    releasedRequests.formUnion(release.requests)
  }
}

/// A growth item the list holds.
enum HeldGrowth {
  case resolve(ScheduledResolve)
  case mutation(TimelineMutation, request: Int?)

  var rowID: TimelineRowID {
    switch self {
    case .resolve(let resolve): resolve.rowID
    case .mutation(.growth(let id, _), _): id
    case .mutation: TimelineRowID("")
    }
  }

  var request: Int? {
    if case .mutation(_, let request) = self { return request }
    return nil
  }

  var isResolve: Bool {
    if case .resolve = self { return true }
    return false
  }
}
