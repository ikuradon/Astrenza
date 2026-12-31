import NostrKit
import RelayCore
import StoreCore

/// Completed ranges per relay and author for the home kinds (decision 0002, "Coverage per author"): an author is covered
/// on a relay for a range if a completed interval of that relay has a shape that names the author and every home kind
/// (or no kinds), and nothing else (no ids, no tag conditions). Built from the store (`load`) and kept current by the
/// sync machine as the shell confirms each interval it recorded.
public struct CoverageSnapshot: Hashable, Sendable {
  public let kinds: [Int]
  public private(set) var ranges: [RelayURL: [PublicKey: [ClosedRange<Int64>]]] = [:]
  /// Who was covered on a relay up to `cutThrough` or before, until a clean-up by age deleted what was there.
  private var cutAuthors: [RelayURL: Set<PublicKey>] = [:]
  /// The newest second a clean-up deleted from.
  private var cutThrough = Int64.min

  public init(kinds: [Int]) {
    self.kinds = Array(Set(kinds)).sorted()
  }

  /// True when a completed interval of this shape covers its authors for the home kinds: the shape names authors and
  /// implies the query of those authors and the home kinds (`ShapeCoverage.implies`, the one rule for every shape).
  public func covers(_ shape: FilterShape) -> Bool {
    guard let authors = shape.authors else { return false }
    return ShapeCoverage.implies(shape, Filter(authors: authors, kinds: kinds).shape)
  }

  /// Adds a completed interval (overlapping and adjacent ranges merge). Intervals of other shapes are ignored.
  public mutating func record(_ interval: CoverageInterval) {
    guard interval.since <= interval.until, covers(interval.shape) else { return }
    for author in interval.shape.authors ?? [] {
      let merged = ClosedRange.merged((ranges[interval.relay]?[author] ?? []) + [interval.since...interval.until])
      ranges[interval.relay, default: [:]][author] = merged
    }
  }

  /// Withdraws a claim (`ShapeCoverage.withdraw`): every author it may name (all of them when it names none) loses its
  /// range on the relay, when its kinds may meet the home kinds. It only ever removes coverage.
  public mutating func withdraw(_ interval: CoverageInterval) {
    guard interval.since <= interval.until, let authors = ranges[interval.relay] else { return }
    guard interval.shape.mayShareEvents(with: Filter(kinds: kinds).shape) else { return }
    for (author, covered) in authors where interval.shape.authors?.contains(author) ?? true {
      ranges[interval.relay]?[author] = ClosedRange.cutting(interval.since...interval.until, from: covered)
    }
  }

  /// Nobody is covered up to this second any more, and it is known who was.
  mutating func cut(through second: Int64) {
    for (relay, authors) in ranges {
      noteCut(authors.filter { ($0.value.first?.lowerBound ?? .max) <= second }.keys, on: relay, through: second)
      ranges[relay] = authors.mapValues { ClosedRange.cutting(.min...second, from: $0) }
    }
    cutThrough = max(cutThrough, second)
  }

  private mutating func noteCut(_ authors: some Sequence<PublicKey>, on relay: RelayURL, through second: Int64) {
    cutAuthors[relay, default: []].formUnion(authors)
    cutThrough = max(cutThrough, second)
  }

  /// Takes over what clean-ups cut on the relay, as the store wrote it down.
  public mutating func takeCut(_ cut: CutCoverage, on relay: RelayURL) {
    for shape in cut.shapes where covers(shape) { noteCut(shape.authors ?? [], on: relay, through: cut.through) }
  }

  /// Takes over what clean-ups cut in the other one.
  public mutating func takeCut(of other: CoverageSnapshot) {
    cutAuthors.merge(other.cutAuthors) { $0.union($1) }
    cutThrough = max(cutThrough, other.cutThrough)
  }

  /// Since when the author has been covered on the relay: what is missing after it is a hole. A clean-up moves it to
  /// what it left, also when it left none of the author's coverage before a hole.
  func start(of author: PublicKey, on relay: RelayURL) -> Int64? {
    let oldest = covered(author, on: relay).first?.lowerBound
    guard cutAuthors[relay]?.contains(author) == true else { return oldest }
    return min(oldest ?? .max, cutThrough + 1)
  }

  /// The ranges of the author completed on the relay, merged and sorted.
  public func covered(_ author: PublicKey, on relay: RelayURL) -> [ClosedRange<Int64>] {
    ranges[relay]?[author] ?? []
  }

  /// The upper end of the newest range every one of the authors has on the relay (the lowest such end), or nil when
  /// one of them has none: where a resume of these authors on this relay starts.
  public func upper(of authors: [PublicKey], on relay: RelayURL) -> Int64? {
    var lowest: Int64?
    for author in authors {
      guard let upper = covered(author, on: relay).last?.upperBound else { return nil }
      lowest = min(lowest ?? upper, upper)
    }
    return lowest
  }

  /// Takes one second of an author as answered on the relay.
  mutating func takeAnswer(at second: Int64, of author: PublicKey, on relay: RelayURL) {
    ranges[relay, default: [:]][author] = ClosedRange.merged(covered(author, on: relay) + [second...second])
  }

  /// Of the author's holes, those that begin below the newest second one of these relays answered for.
  func answered(
    _ holes: [ClosedRange<Int64>], of author: PublicKey, by relays: some Sequence<RelayURL>
  ) -> [ClosedRange<Int64>] {
    guard !holes.isEmpty else { return [] }
    let newest = relays.compactMap { covered(author, on: $0).last?.upperBound }.max() ?? .min
    return holes.filter { $0.lowerBound < newest }
  }

  /// Reads the coverage of the relays from the store: every recorded filter shape of each relay that covers the home
  /// kinds, its completed intervals, and what a clean-up cut of them.
  public static func load(
    from store: some CoverageStore, account: PublicKey, relays: [RelayURL], kinds: [Int]
  ) throws -> CoverageSnapshot {
    var snapshot = CoverageSnapshot(kinds: kinds)
    for relay in Set(relays).sorted() {
      for shape in try store.filterShapes(relay: relay, account: account).sorted() where snapshot.covers(shape) {
        for range in try store.completedIntervals(relay: relay, shape: shape, account: account) {
          snapshot.record(
            CoverageInterval(relay: relay, shape: shape, since: range.lowerBound, until: range.upperBound))
        }
      }
      if let cut = try store.cutCoverage(relay: relay, account: account) { snapshot.takeCut(cut, on: relay) }
    }
    return snapshot
  }
}

/// Gaps of the home timeline in a window (decision 0002, "Gaps"; plan 5.3): for each followed author the ranges no relay
/// routed for that author completed. An author whose every route cannot serve the account, or who is outside the budget
/// or the mode, has no gaps: it is listed for relay diagnostics instead. So is an author whose relays are all down (the
/// plan unrouted it as `unreachable`) until a relay that reads it connects again (`SyncMachine.listedUnreachable`), not
/// when a cooldown ends, so its rows do not leave and come back with every retry: its missing ranges are kept apart
/// (`unreachable`), for the rows that leave because of it. A relay that is down but not degraded keeps its authors' gaps.
/// The account's own posts, read beside the follows' (`OutboxPlan.ownAuthor`), make no gap either.
public struct GapReport: Hashable, Sendable {
  /// Authors with missing ranges in the window, merged and sorted.
  public var missing: [PublicKey: [ClosedRange<Int64>]] = [:]
  /// Of `missing`, what a relay that reads the author answered above: it said by it that there is more. What lies above
  /// everything answered for is still being asked for.
  public var answered: [PublicKey: [ClosedRange<Int64>]] = [:]
  /// Where a row ends and the next begins though somebody lacks both sides (`SyncMachine.cuts(in:)`), oldest first.
  var cuts: [Int64] = []
  /// Authors listed in relay diagnostics instead of shown as gaps, with the reason.
  public var listed: [PublicKey: UnroutedReason] = [:]
  /// The missing ranges of the authors listed as unreachable, merged and sorted: not gaps while they are listed. Also
  /// those of a hashtag's relays that do not answer now (`OwnRelayGaps.isAway`), without a listing.
  public var unreachable: [PublicKey: [ClosedRange<Int64>]] = [:]

  public init() {}

  /// The gap rows of the timeline: the union of every author's missing ranges, cut at `cuts`.
  public var rows: [ClosedRange<Int64>] {
    var rows = ClosedRange.merged(missing.values.flatMap { $0 })
    for cut in cuts {
      guard let index = rows.firstIndex(where: { $0.contains(cut) && $0.lowerBound < cut }) else { continue }
      rows.replaceSubrange(
        index...index, with: [rows[index].lowerBound...(cut - 1), cut...rows[index].upperBound])
    }
    return rows
  }

  /// The missing ranges of each author listed as unreachable, in a stable order (by their ranges).
  public var unreachableRanges: [[ClosedRange<Int64>]] {
    let bounds = { (ranges: [ClosedRange<Int64>]) in ranges.flatMap { [$0.lowerBound, $0.upperBound] } }
    return unreachable.values.sorted { bounds($0).lexicographicallyPrecedes(bounds($1)) }
  }

  /// `lowerBounds` moves an author's start of the window (an author without one starts at the window's); `unreachable`
  /// names the authors listed as unreachable while the plan routes them again (`SyncMachine.listedUnreachable`).
  public static func compute(
    plan: OutboxPlan, routes: [PublicKey: AuthorRoute], coverage: CoverageSnapshot, window: ClosedRange<Int64>,
    lowerBounds: [PublicKey: Int64] = [:], unreachable: Set<PublicKey> = []
  ) -> GapReport {
    compute(
      plan: plan, routes: routes, coverage: coverage, window: window, lowerBounds: lowerBounds,
      unreachable: unreachable, own: nil)
  }

  /// `own`: in own-relays mode, how each relay is judged beside all of them together. `answers`: up to when each relay
  /// answered for somebody (`SyncMachine.answers(over:)`; nil: `answered` stays empty).
  static func compute(
    plan: OutboxPlan, routes: [PublicKey: AuthorRoute], coverage: CoverageSnapshot, window: ClosedRange<Int64>,
    lowerBounds: [PublicKey: Int64] = [:], unreachable: Set<PublicKey> = [], own: OwnRelayGaps?,
    answers: CoverageSnapshot? = nil
  ) -> GapReport {
    var report = GapReport()
    for author in plan.follows {
      let listedUnreachable = plan.unrouted[author] == .unreachable || unreachable.contains(author)
      if let reason = plan.unrouted[author], reason != .unreachable {
        report.listed[author] = reason
        continue
      }
      let lower = lowerBounds[author] ?? window.lowerBound
      guard lower <= window.upperBound else {
        if listedUnreachable { report.listed[author] = .unreachable }
        continue
      }
      let routed = routeRelays(of: author, plan: plan, routes: routes)
      let covered = ClosedRange.merged(routed.flatMap { coverage.covered(author, on: $0) })
      let uncovered = subtract(covered, from: lower...window.upperBound)
      let relays = plan.relaysByAuthor[author] ?? []
      let each = own?.missing(of: author, on: relays, coverage: coverage, window: window) ?? []
      let all = own == nil ? uncovered : ClosedRange.merged(uncovered + each.flatMap(\.holes))
      let missing = own?.isAlone == true ? ClosedRange.merged(each.flatMap(\.holes)) : all
      if listedUnreachable || own?.isAway(relays) == true, !all.isEmpty { report.unreachable[author] = all }
      if listedUnreachable {
        report.listed[author] = .unreachable
      } else if !missing.isEmpty {
        report.missing[author] = missing
        guard let answers else { continue }
        let together = own?.isAlone == true ? [] : answers.answered(uncovered, of: author, by: routed)
        let answered = together + each.flatMap { answers.answered($0.holes, of: author, by: [$0.relay]) }
        if !answered.isEmpty { report.answered[author] = own == nil ? answered : ClosedRange.merged(answered) }
      }
    }
    return report
  }

  /// The relays whose coverage counts for the author: its routes and the relays the plan reads it from.
  public static func routeRelays(
    of author: PublicKey, plan: OutboxPlan, routes: [PublicKey: AuthorRoute]
  ) -> Set<RelayURL> {
    Set(routes[author]?.relays ?? []).union(plan.relaysByAuthor[author] ?? [])
  }

  /// The parts of `window` outside the sorted, merged `ranges`.
  public static func subtract(_ ranges: [ClosedRange<Int64>], from window: ClosedRange<Int64>) -> [ClosedRange<Int64>] {
    var result: [ClosedRange<Int64>] = []
    var start = window.lowerBound
    for range in ranges where range.upperBound >= start && range.lowerBound <= window.upperBound {
      if range.lowerBound > start { result.append(start...(range.lowerBound - 1)) }
      guard range.upperBound < window.upperBound else { return result }
      start = max(start, range.upperBound + 1)
    }
    if start <= window.upperBound { result.append(start...window.upperBound) }
    return result
  }
}
