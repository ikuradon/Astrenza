import NostrKit
import RelayCore
import RelayWorld
import SyncCore

// Debug builds only, like the world loop.
#if DEBUG
  extension HomeWorldPlan {
    /// Relay B goes away for a while, and its authors post more meanwhile than a resume fetches: when it comes back,
    /// its resume leaves a gap between the posts shown before the outage and the newest ones (UX-3: a gap row in the
    /// middle of the timeline). While it is away, the time since its last resume is a gap too.
    static func addOutage(_ timeline: inout [Timed], _ random: inout SeededRandom) {
      let relay = relays[1]
      let start = random.int64(in: 14_000...18_000)
      let end = start + random.int64(in: 4_000...5_500)
      timeline.append(Timed(at: start, action: .outage(relay)))
      timeline.append(Timed(at: end, action: .reachable(relay)))
      let count = Int(random.int64(in: outageBurst))
      let authorsOfB = (0..<authors.count).filter { relayOfAuthor[$0] == 1 }
      for number in 0..<count {
        let at = start + Int64(number) * (end - start) / Int64(count)
        let index = authorsOfB[Int(random.int64(in: 0...Int64(authorsOfB.count - 1)))]
        let note = authors[index].sign(
          createdAt: World.epoch + at / 1000, kind: 1,
          content: text(lines: Int(random.int64(in: 1...4)), label: "away \(number)", &random))
        timeline.append(Timed(at: at, action: .publish(note, relays: [relay])))
      }
    }

    /// Posts relay B's authors make while it is away: more than its resume fetches (two pages of 40).
    static let outageBurst: ClosedRange<Int64> = 100...130
  }

  /// The gap rows of the world's home timeline and their loads (decision 0002, UX-3), as the app's sync reports and
  /// fills them, and the relay drops a workload exercise makes.
  extension HomeWorld {
    /// The gap rows of the home timeline now (`SyncMachine.homeGaps`, as the app's `SyncState.gaps`).
    public var gaps: [ClosedRange<Int64>] {
      world.sync?.homeGaps(unixNow: world.unixNow).rows ?? []
    }

    /// The relay becomes unreachable and drops its connection now (a workload exercise: a gap load that stalls).
    public mutating func outage(_ relay: RelayURL) {
      world.setUnreachable(true, relay: relay)
      world.relayDrops(relay)
    }

    /// The relay becomes reachable again.
    public mutating func reachable(_ relay: RelayURL) {
      world.setUnreachable(false, relay: relay)
    }

    /// The state of the sync's connection to the relay.
    public func link(_ relay: RelayURL) -> RelayStatus.Link? {
      world.sync?.statuses[relay]?.link
    }

    /// The user tapped a gap row: the sync pages the range's missing pieces from `end` (`SyncInput.fillGap`), as
    /// `Sync.fillGap(_:end:)` does.
    public mutating func fillGap(_ range: ClosedRange<Int64>, end: GapEnd = .newer) {
      world.syncInput(.fillGap(GapFillRequest(range, end: end)))
    }

    /// A gap fill runs (`SyncMachine.isFillingGap`, as the app's `SyncState.fillingGap`).
    public var isFillingGap: Bool { world.sync?.isFillingGap ?? false }

    /// How gap fills stopped so far (`SyncMachine.gapStops`): a fill's result is what it logged after it started.
    public var gapStops: GapStopLog { world.sync?.gapStops ?? GapStopLog() }
  }
#endif
