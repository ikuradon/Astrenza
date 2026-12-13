import AstrenzaCore
import NostrKit
import RelayCore

// Gap rows and loading them on demand (UX-3).
extension SyncMachine {
  /// Pages the range on every relay of the plan for the authors it has not completed there (UX-3: loaded on demand),
  /// as fill number `fills` (its ranges and stops carry it). The window ends at now at the latest: nothing after now
  /// can have been fetched.
  mutating func fillGap(_ requested: ClosedRange<Int64>, _ output: inout [SyncCommand]) {
    fills += 1
    fillGap(requested, as: fills, &output)
  }

  /// Pages the range as fill number `fill` (a gap the user loads, or the automatic backfill's), for the authors it has
  /// not completed in `covered` (default: the confirmed coverage).
  mutating func fillGap(
    _ requested: ClosedRange<Int64>, as fill: Int, over covered: CoverageSnapshot? = nil, _ output: inout [SyncCommand]
  ) {
    let covered = covered ?? coverage
    guard pathAvailable, foreground else {
      let reason: PauseReason = pathAvailable ? .background : .networkPathDown
      output.append(.report(.paused(reason)))
      gapStops.append(.paused(reason), fills: [fill])
      return
    }
    guard requested.lowerBound <= unixNow else { return }
    let window = requested.lowerBound...min(requested.upperBound, unixNow)
    for relay in plan.relays {
      var authors: [PublicKey] = []
      var top = window.lowerBound
      for author in relays[relay]?.authors ?? [] {
        guard let missing = GapReport.subtract(covered.covered(author, on: relay), from: window).last else { continue }
        authors.append(author)
        top = max(top, missing.upperBound)
      }
      guard !authors.isEmpty else { continue }
      // From the newest second still missing: what earlier fills recorded is not fetched again.
      startRange(
        RangePlan(relay: relay, purpose: .gap, authors: authors, since: window.lowerBound, until: top, fills: [fill]),
        &output)
    }
  }

  /// A gap fill the user asked for runs: its ranges page, or wait for retention while the path is up and the app is in
  /// the foreground. The gap row shows its loading state while it does (`Sync.fillGap`). The automatic backfill's
  /// ranges do not count (`isBackfilling`).
  public var isFillingGap: Bool {
    let backfill = backfill?.fill
    return ranges.values.contains { $0.purpose == .gap && $0.fills.contains { $0 != backfill } }
      || (held.contains { $0.purpose == .gap && $0.fills.contains { $0 != backfill } } && pathAvailable && foreground)
  }

  /// Gap fill `fill` runs (its ranges page, or wait for retention while paging may run): one fill waits for and
  /// reports only its own ranges, so a fill that completed is not held or failed by another that stalls.
  public func isFilling(_ fill: Int) -> Bool {
    ranges.values.contains { $0.fills.contains(fill) }
      || (held.contains { $0.fills.contains(fill) } && pathAvailable && foreground)
  }

  /// The gaps of the home timeline in the window, from the coverage this machine holds.
  public func gaps(in window: ClosedRange<Int64>) -> GapReport {
    GapReport.compute(plan: plan, routes: routes, coverage: coverage, window: window)
  }

  /// The gaps of the home timeline from where it starts to `unixNow`. A live stream records its coverage only when its
  /// piece ends, so the time since a relay's live stream was sent counts as covered for its authors while it runs on
  /// an open connection; a relay that is down keeps that time as a gap until it resumes. Not from the stream's `since`:
  /// up to when it was sent, the stream returns only its newest page of what the relay stored (its limit), so posts
  /// made while the relay was away beyond that page stay a gap (UX-3).
  ///
  /// An author's gaps start at the window's start, or at its oldest stored coverage when that is below the window
  /// (`gapLowerBounds`), so every hole between the stretches the app covered within the reach is a gap row, on every
  /// launch: the older part of an absence too, which the resume does not page (only its newest pages) and a gap row
  /// loads only its own range of. A row below an author's oldest stored coverage, the part of a first resume cut short
  /// that the window no longer reaches, does not come back.
  public func homeGaps(unixNow: Int64) -> GapReport {
    homeGaps(unixNow: unixNow, over: coverage)
  }

  /// The gaps of the home timeline over `coverage` (`homeGaps(unixNow:)`).
  func homeGaps(unixNow: Int64, over coverage: CoverageSnapshot) -> GapReport {
    var coverage = coverage
    for (relay, state) in relays where state.live != nil && statuses[relay]?.link == .open {
      guard let since = state.liveSent, since <= unixNow, !state.authors.isEmpty else { continue }
      let shape = Filter(authors: state.authors, kinds: config.kinds).shape
      coverage.record(CoverageInterval(relay: relay, shape: shape, since: since, until: unixNow))
    }
    let window = windowStart...max(windowStart, unixNow)
    return GapReport.compute(
      plan: plan, routes: routes, coverage: coverage, window: window, lowerBounds: gapLowerBounds())
  }

  /// Where each author's gaps start: at its oldest stored coverage on its route relays when that is below the window's
  /// start, else at the window's start, and never before `reachStart`. Below the window nothing under the oldest
  /// coverage is a gap: the app never covered that time, so a row there would mark history, not a hole. Every hole above
  /// the floor in the union of the route relays' coverage is one, also the older part of an absence after a relaunch
  /// that did not load it: the floor comes from what the store holds, never from when the sync started, so such a row
  /// lasts until it is loaded or falls out of the reach. Inside the window the window's start counts, so the part of a
  /// first resume cut short below its pages keeps its row while the window reaches it. Authors without stored coverage
  /// there start at the window's start (they are left out).
  func gapLowerBounds() -> [PublicKey: Int64] {
    var bounds: [PublicKey: Int64] = [:]
    for author in plan.follows {
      let starts = GapReport.routeRelays(of: author, plan: plan, routes: routes).compactMap {
        storedCoverage.covered(author, on: $0).first?.lowerBound
      }
      guard let oldest = starts.min(), oldest < windowStart else { continue }
      bounds[author] = max(reachStart, oldest)
    }
    return bounds
  }
}

/// How gap fills stopped before they completed, in order (UX-3: the gap row shows why its load failed). A shell reads
/// the stops of its fill (`stops(of:)`, by `SyncMachine.fills`) when it ended; `count` and `stops(since:)` read every
/// fill's. Only the newest `limit` stops, and the stops of the newest `limit` fills, are kept.
public struct GapStopLog: Hashable, Sendable {
  /// Stops logged since the machine started.
  public private(set) var count = 0
  private var recent: [RangeStop] = []
  private var byFill: [Int: [RangeStop]] = [:]

  public static let limit = 64

  public init() {}

  mutating func append(_ stop: RangeStop, fills: [Int]) {
    count += 1
    recent.append(stop)
    if recent.count > Self.limit { recent.removeFirst(recent.count - Self.limit) }
    for fill in fills { byFill[fill, default: []].append(stop) }
    if let newest = byFill.keys.max() { byFill = byFill.filter { $0.key > newest - Self.limit } }
  }

  /// The stops of gap fill `fill`, in order.
  public func stops(of fill: Int) -> [RangeStop] {
    byFill[fill] ?? []
  }

  /// The stops logged after the log held `count` of them (the newest `limit` at most).
  public func stops(since count: Int) -> [RangeStop] {
    Array(recent.suffix(min(max(self.count - count, 0), recent.count)))
  }
}
