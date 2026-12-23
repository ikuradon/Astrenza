import NostrKit
import RelayCore

/// Gaps in "My relays only" (docs/spec.md, "Relays and data"), where the account's own relays hold different people:
/// what one of them gave says nothing about another, so each is held to what it gave itself. In outbox mode an author
/// writes to every relay they are read from, and one that answered is enough.
struct OwnRelayGaps {
  /// Connected now. Another relay lacks only what lies before the newest it gave: it gives the rest when it is back, and
  /// a row over that time could load nothing.
  var open: Set<RelayURL>
  /// Relays of the plan that were down until their cooldown ended and have not connected since: their rows left, and do
  /// not come back with every retry.
  var down: Set<RelayURL> = []
  /// Where an author's gaps start on each relay, when that is below the window's start.
  var lowerBounds: [RelayURL: [PublicKey: Int64]] = [:]

  /// What these relays lack of the author's time in the window. One that never answered for the author has nothing to
  /// measure a hole by.
  func missing(
    of author: PublicKey, on relays: [RelayURL], coverage: CoverageSnapshot, window: ClosedRange<Int64>
  ) -> [ClosedRange<Int64>] {
    relays.flatMap { relay -> [ClosedRange<Int64>] in
      let covered = coverage.covered(author, on: relay)
      guard let newest = covered.last?.upperBound, !down.contains(relay) else { return [] }
      let lower = lowerBounds[relay]?[author] ?? window.lowerBound
      let upper = open.contains(relay) ? window.upperBound : min(newest, window.upperBound)
      return lower <= upper ? GapReport.subtract(covered, from: lower...upper) : []
    }
  }
}

extension SyncMachine {
  /// How each own relay is judged now; nil in outbox mode. `floors`: from each relay's own start (`ownFloor`), not from
  /// the start of the window asked about.
  func ownRelayGaps(floors: Bool = false) -> OwnRelayGaps? {
    guard config.mode == .ownRelays else { return nil }
    let open = plan.relays.filter { statuses[$0]?.link == .open }
    var gaps = OwnRelayGaps(open: Set(open), down: failedAfterCooldown)
    guard floors else { return gaps }
    for relay in plan.relays {
      for author in plan.follows {
        let floor = ownFloor(of: author, on: relay)
        if floor < windowStart { gaps.lowerBounds[relay, default: [:]][author] = floor }
      }
    }
    return gaps
  }

  /// Where the author's gaps start on one relay: at the oldest stored coverage there when that is below the window's
  /// start, as `gapLowerBounds` has it for all of an author's relays. In a timeline of its own, where that starts.
  func ownFloor(of author: PublicKey, on relay: RelayURL) -> Int64 {
    if let shownFrom { return shownFrom }
    guard let oldest = storedCoverage.covered(author, on: relay).first?.lowerBound, oldest < windowStart else {
      return windowStart
    }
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
