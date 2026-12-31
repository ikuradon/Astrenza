import NostrKit
import RelayCore

/// Gaps in "My relays only" (docs/spec.md, "Relays and data"), where the account's own relays hold different people:
/// what one of them gave says nothing about another, so each is held to what it gave itself. In outbox mode an author
/// writes to every relay they are read from, and one that answered is enough. A hashtag's timeline is judged so too
/// (`SyncConfig.authorsAreRelays`).
struct OwnRelayGaps {
  /// Answering now. Another relay lacks only what lies before the newest it gave: it gives the rest when it is back, and
  /// a row over that time could load nothing.
  var open: Set<RelayURL>
  /// Relays of the plan that were down until their cooldown ended and have not connected since: their rows left, and do
  /// not come back with every retry.
  var down: Set<RelayURL> = []
  /// Where an author's gaps start on each relay, when that is below the window's start.
  var lowerBounds: [RelayURL: [PublicKey: Int64]] = [:]
  /// A hashtag's: what no relay gave is no gap by itself, for that time is missing on relays that cannot be reached too.
  var isAlone = false

  /// The author's relay does not answer now. What it lacks is no gap the user could load, but not here either.
  func isAway(_ relays: [RelayURL]) -> Bool { isAlone && !relays.contains(where: open.contains) }

  /// What each of these relays lacks of the author's time in the window. One that never answered for the author has
  /// nothing to measure a hole by, unless it is all there is and answers now.
  func missing(
    of author: PublicKey, on relays: [RelayURL], coverage: CoverageSnapshot, window: ClosedRange<Int64>
  ) -> [(relay: RelayURL, holes: [ClosedRange<Int64>])] {
    relays.compactMap { relay in
      let covered = coverage.covered(author, on: relay)
      let isOpen = open.contains(relay)
      let newest = isOpen && isAlone ? window.upperBound : covered.last?.upperBound
      guard let newest, !down.contains(relay) else { return nil }
      let lower = lowerBounds[relay]?[author] ?? window.lowerBound
      let upper = isOpen ? window.upperBound : min(newest, window.upperBound)
      return lower <= upper ? (relay, GapReport.subtract(covered, from: lower...upper)) : nil
    }
  }
}

extension SyncMachine {
  /// The relay answers now, or would if it were asked.
  public func isReached(_ relay: RelayURL) -> Bool {
    statuses[relay].map { ($0.link == .open || isResting(relay)) && !$0.authQuestionOpen } ?? false
  }

  /// How each own relay is judged now; nil in outbox mode. `floors`: from each relay's own start (`ownFloor`), not from
  /// the start of the window asked about.
  func ownRelayGaps(floors: Bool = false) -> OwnRelayGaps? {
    guard config.mode == .ownRelays || config.authorsAreRelays else { return nil }
    var gaps = OwnRelayGaps(open: Set(plan.relays.filter(isReached)), down: failedAfterCooldown)
    gaps.isAlone = config.authorsAreRelays
    guard floors else { return gaps }
    for relay in plan.relays {
      for author in plan.follows {
        let floor = ownFloor(of: author, on: relay)
        if floor < windowStart { gaps.lowerBounds[relay, default: [:]][author] = floor }
      }
    }
    return gaps
  }

  /// The gap rows of the report with an author read from a relay that was reached: the user can load something there.
  /// Nil in Home, where nobody asks.
  public func reachedRows(of report: GapReport) -> [ClosedRange<Int64>]? {
    guard shownFrom != nil else { return nil }
    let missing = report.missing.filter { author, _ in
      plan.relaysByAuthor[author]?.contains(where: reached.contains) ?? false
    }
    return ClosedRange.merged(missing.values.flatMap { $0 })
  }

  /// Where the author's gaps start on one relay: at the oldest stored coverage there when that is below the window's
  /// start, as `gapLowerBounds` has it for all of an author's relays. In a timeline of its own, where that starts.
  func ownFloor(of author: PublicKey, on relay: RelayURL) -> Int64 {
    if let shownFrom { return shownFrom }
    guard let oldest = storedCoverage.start(of: author, on: relay), oldest < windowStart else { return windowStart }
    return max(reachStart, oldest)
  }

  /// `homeFloor` in own-relays mode: the newest start over the relays as well, or what a relay the account added lately
  /// has below its own start would be asked for by nobody. A relay that is down keeps its part in it.
  var ownHomeFloor: Int64? {
    let relays = Set(ownReadRelays).subtracting(cannotServe.keys)
    guard !relays.isEmpty else { return nil }
    return plan.follows.flatMap { author in relays.map { ownFloor(of: author, on: $0) } }.max() ?? shownFrom
      ?? windowStart
  }
}
