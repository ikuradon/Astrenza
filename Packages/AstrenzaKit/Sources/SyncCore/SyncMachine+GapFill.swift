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
    let fill = fills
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
        guard let missing = GapReport.subtract(coverage.covered(author, on: relay), from: window).last else { continue }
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

  /// A gap fill runs: gap ranges page, or wait for retention while the path is up and the app is in the foreground.
  /// The gap row shows its loading state while it does (`Sync.fillGap`).
  public var isFillingGap: Bool {
    ranges.values.contains { $0.purpose == .gap }
      || (held.contains { $0.purpose == .gap } && pathAvailable && foreground)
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

  /// The gaps of the home timeline from where it starts to `unixNow`. Coverage is recorded by pages only, never by a
  /// live stream, so the time since a relay's live stream was sent counts as covered for its authors while it runs on
  /// an open connection; a relay that is down keeps that time as a gap until it resumes. Not from the stream's `since`:
  /// up to when it was sent, the stream returns only its newest page of what the relay stored (its limit), so posts
  /// made while the relay was away beyond that page stay a gap (UX-3).
  ///
  /// After an absence longer than the initial window, an author's gaps start where its stored coverage ends instead
  /// (`gapLowerBounds`), so the older part of the absence is a gap row too: the resume pages only its newest pages, and
  /// a gap row loads only its own range, so nothing else would ever mark it.
  public func homeGaps(unixNow: Int64) -> GapReport {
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

  /// Where each author's gaps start when its stored coverage ends before the window: one second above the newest
  /// stored coverage on its route relays, but not before `reachStart`. Authors without stored coverage there, or whose
  /// coverage reaches into the window, start at the window's start (they are left out). The newest end, not the oldest:
  /// a relay that last served the author long ago would otherwise reopen time another relay already gave.
  func gapLowerBounds() -> [PublicKey: Int64] {
    var bounds: [PublicKey: Int64] = [:]
    for author in plan.follows {
      let ends = GapReport.routeRelays(of: author, plan: plan, routes: routes).compactMap {
        storedCoverage.covered(author, on: $0).last?.upperBound
      }
      guard let end = ends.max(), end < windowStart - 1 else { continue }
      bounds[author] = max(reachStart, end + 1)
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
