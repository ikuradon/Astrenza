import NostrKit
import RelayCore

/// The one place coverage claims are made (decisions 0002, "Sync, coverage and gaps", and 0005, section 2): every pager
/// of the machine, a home range, a live stream's piece or a query's range, asks it what an end may claim and records
/// through it. A claim goes to the shell as `recordCompleted` and counts as coverage only once the shell confirms the
/// write (`coverageRecorded`).
///
/// - A range that completed (a NIP-67 `finish` hint, or two empty pages, decided by its `RangePager`) claims all of it.
/// - A range that stopped part way and keeps what it fetched (out of pages, out of time, a saturated second, or an
///   interruption under a policy that keeps it) claims per author the top every piece naming the author fetched
///   (`fetchedTops`). Every other end claims nothing.
/// - Nothing is claimed over an event the store did not write: a claim is cut one second above the newest of them.
public struct CoverageRecorder: Hashable, Sendable {
  /// The coverage of the home kinds the shell confirmed.
  public internal(set) var coverage: CoverageSnapshot
  /// Live pieces asked to be recorded and not confirmed: a resume and the next stream start above them, as they would
  /// above stored coverage, while the gaps count only what was confirmed.
  var unconfirmedLive: [CoverageInterval] = []
  /// Paged intervals asked to be recorded and not confirmed: the backfill starts above them (`asked`), so it does not
  /// fetch again the pages a resume just recorded.
  var unconfirmedPaged: [CoverageInterval] = []
  /// Withdrawals made while claims were unconfirmed: each is applied again to whatever a later confirmation adds, so a
  /// claim asked for before a withdrawal never brings the withdrawn range back.
  var withdrawals: [CoverageInterval] = []
  #if DEBUG
    /// A broken rule a test switched on.
    var mutant: CoverageMutant?
  #endif

  init(coverage: CoverageSnapshot) {
    self.coverage = coverage
  }

  /// What a paged range's end may claim.
  enum Claim: Hashable, Sendable {
    /// All of the completed interval.
    case whole(CoverageInterval)
    /// The top each author's pieces fetched (`fetchedTops`); the stop is reported.
    case fetchedTops(RangeStop)
    /// Nothing; the stop is reported.
    case nothing(RangeStop)
  }

  /// The claim of a range that ended as `how`. `keepsTopWhenInterrupted`: the range keeps what its pages fetched when
  /// its relay went away or silent, the app paused or the backfill gave way (`keepsFetchedTop`); a resume does not, as
  /// the next resume pages again from the coverage.
  static func claim(_ how: RangeEnd, keepsTopWhenInterrupted: Bool) -> Claim {
    switch how {
    case .completed(let interval): .whole(interval)
    case .stalled(.pageBudget): .fetchedTops(.stalled(.pageBudget))
    case .stopped(.timeLimit): .fetchedTops(.timeLimit)
    // A second holding more than a page stays a gap; what was fetched above it is recorded.
    case .stalled(.saturatedSecond(let second)): .fetchedTops(.stalled(.saturatedSecond(second)))
    case .stalled(let reason) where keepsTopWhenInterrupted && keepsFetchedTop(.stalled(reason)):
      .fetchedTops(.stalled(reason))
    case .stopped(let stop) where keepsTopWhenInterrupted && keepsFetchedTop(stop): .fetchedTops(stop)
    case .stalled(let reason): .nothing(.stalled(reason))
    case .stopped(let stop): .nothing(stop)
    }
  }

  /// A range that stops in the middle keeps the pages that ended with EOSE (decision 0002, "Gap load"): the relay went
  /// away or went silent, the app paused, or the automatic backfill gave way or reached its bound, which says nothing
  /// against what those pages showed. A refusal, AUTH, a replan or a relay that cannot serve keeps the conservative rule
  /// (nothing recorded).
  static func keepsFetchedTop(_ stop: RangeStop) -> Bool {
    switch stop {
    case .stalled(.unreachable), .stalled(.silent), .paused, .backfillStopped: true
    default: false
    }
  }

  /// The top of the range each author's pieces fetched (decision 0002, "Coverage per author"). A piece fetched down to
  /// its oldest event (that second may be cut) and above any saturated second; a finished piece fetched all of it. An
  /// author is covered down to the highest bound among the pieces that name it, and not at all while one of them has
  /// not answered a page with EOSE (nothing is known about its part of the range). The authors go in groups by that
  /// bound, each under a shape naming only them: a piece that lost its answer costs its own authors, not the relay's.
  /// Nothing when a piece's relay hinted `auth` (NIP-67). `dropped` and `unproven`: authors a piece stopped naming
  /// before it ended (a gap fill's authors its coverage holds by now), with the bound the piece proved for them then,
  /// or none; they count as that piece's authors with that bound.
  static func fetchedTops(
    relay: RelayURL, pager: RangePager, since: Int64, until: Int64, dropped: [PublicKey: Int64] = [:],
    unproven: Set<PublicKey> = []
  ) -> [CoverageInterval] {
    let pieces = pager.pieces
    // An `auth` hint: what the relay sent an unauthenticated reader may be filtered, so nothing is complete.
    guard !pieces.isEmpty, !pieces.contains(where: \.authHinted) else { return [] }
    let authors = pager.filter.authors ?? []
    var lower = dropped.mapValues { max(since, $0) }
    var unanswered = unproven
    for piece in pieces {
      let bound = provenBound(of: piece, since: since)
      for author in piece.filter.authors ?? authors {
        if let bound {
          lower[author] = max(lower[author] ?? since, bound)
        } else {
          unanswered.insert(author)
        }
      }
    }
    var groups: [Int64: [PublicKey]] = [:]
    for author in authors where !unanswered.contains(author) {
      guard let start = lower[author], start <= until else { continue }
      groups[start, default: []].append(author)
    }
    return groups.keys.sorted().map { start in
      // Every condition of the paged filter stays, only the authors narrow: a shape of the authors and kinds alone
      // would claim, for a tag query, the untagged events no page asked for.
      var part = pager.filter
      part.authors = groups[start] ?? []
      return CoverageInterval(relay: relay, shape: part.shape, since: start, until: until)
    }
  }

  /// The lowest second down to which a piece's pages proved its range for its authors: `since` once it finished,
  /// else one above its oldest event and above any saturated second; none before a page of it ended with EOSE.
  static func provenBound(of piece: PagerMachine, since: Int64) -> Int64? {
    var bound: Int64?
    if piece.status == .done {
      bound = since
    } else if let oldest = piece.oldest {
      bound = oldest + 1
    }
    if let fetched = bound, let saturated = piece.saturatedSeconds.max() { bound = max(fetched, saturated + 1) }
    return bound
  }

  /// Asks the shell to record an interval of a paged range, cut above the newest event of it the store did not write
  /// (`unstoredNewest`, reported with `unstored`); returns what was asked. `sent` is the shape the range's requests
  /// were recorded under: a part of it (`fetchedTops`) has its own shape, which the store learns here.
  mutating func recordPaged(
    _ interval: CoverageInterval, sent: FilterShape, unstoredNewest: Int64?, unstored: [EventID],
    _ output: inout [SyncCommand]
  ) -> CoverageInterval? {
    var kept: CoverageInterval? = interval
    var unstoredNewest = unstoredNewest
    #if DEBUG
      if mutant == .unstoredIgnored { unstoredNewest = nil }
    #endif
    if let newest = unstoredNewest, newest >= interval.since {
      kept =
        newest < interval.until
        ? CoverageInterval(relay: interval.relay, shape: interval.shape, since: newest + 1, until: interval.until) : nil
      output.append(.report(.coverageCut(interval, kept: kept, unstored: unstored)))
    }
    if let kept {
      if kept.shape != sent { output.append(.recordFilterShape(kept.relay, kept.shape)) }
      output.append(.recordCompleted(kept))
      unconfirmedPaged.append(kept)
    }
    return kept
  }

  /// Asks the shell to record a live stream's piece under its shape.
  mutating func recordLive(_ interval: CoverageInterval, _ output: inout [SyncCommand]) {
    unconfirmedLive.append(interval)
    output.append(.recordFilterShape(interval.relay, interval.shape))
    output.append(.recordCompleted(interval))
  }

  /// The shell wrote an interval it was asked to record.
  mutating func confirm(_ interval: CoverageInterval) {
    coverage.record(interval)
    unconfirmedLive.removeAll { $0 == interval }
    unconfirmedPaged.removeAll { $0 == interval }
    for withdrawal in withdrawals { coverage.withdraw(withdrawal) }
    if unconfirmedLive.isEmpty, unconfirmedPaged.isEmpty { withdrawals = [] }
  }

  /// Withdraws a claim (a later audit found the relay holds events the store lacks in that range): the shell cuts it
  /// from the stored coverage of every shape that may hold those events, and the coverage held here loses it at once.
  /// A withdrawal never adds coverage, so it needs no confirmation. Nothing withdraws yet; the hook is for an audit that
  /// may only withdraw (NIP-77).
  mutating func withdraw(_ interval: CoverageInterval, _ output: inout [SyncCommand]) {
    guard interval.since <= interval.until else { return }
    #if DEBUG
      if mutant == .withdrawAdds {
        coverage.record(interval)
        output.append(.withdrawCoverage(interval))
        return
      }
    #endif
    coverage.withdraw(interval)
    if !unconfirmedLive.isEmpty || !unconfirmedPaged.isEmpty { withdrawals.append(interval) }
    output.append(.withdrawCoverage(interval))
  }

  /// Retention ran: the coverage read back holds every write that succeeded; a claim whose write failed stays
  /// unrecorded.
  mutating func retained(_ snapshot: CoverageSnapshot) {
    coverage = snapshot
    unconfirmedLive = []
    unconfirmedPaged = []
    withdrawals = []
  }

  /// The confirmed coverage with the live pieces not yet confirmed: where a resume and a stream start.
  var known: CoverageSnapshot {
    var known = coverage
    for interval in unconfirmedLive { known.record(interval) }
    for withdrawal in withdrawals { known.withdraw(withdrawal) }
    return known
  }

  /// Every claim asked for, confirmed or not.
  var asked: CoverageSnapshot {
    var asked = known
    for interval in unconfirmedPaged { asked.record(interval) }
    for withdrawal in withdrawals { asked.withdraw(withdrawal) }
    return asked
  }
}
