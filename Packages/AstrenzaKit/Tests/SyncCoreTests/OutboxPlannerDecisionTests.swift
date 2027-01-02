import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import Testing

@testable import SyncCore

/// The planner decisions of 2026-12-08 (after the S1 measurement): own read relays capped at half the budget (variant
/// A), the tie-break to open relays, and degraded relays. Synthetic keys and example hosts (R12).
struct OutboxPlannerDecisionTests {
  typealias Planner = OutboxPlannerTests

  /// Variant A (owner decision 2026-12-08, S1): own read relays take at most floor(budget / 2) slots.
  @Test(arguments: [(8, 6, 4), (20, 12, 10), (20, 30, 10), (7, 5, 3), (1, 3, 0)])
  func ownReadRelaysAreCappedAtHalfTheBudget(budget: Int, own: Int, expected: Int) {
    let ownRelays = (0..<own).map { Planner.relay(200 + $0) }
    let table = Dictionary(uniqueKeysWithValues: (0..<30).map { ($0, [$0]) })
    let plan = OutboxPlanner.plan(
      OutboxRequest(
        follows: Array(Planner.authors[0..<30]), routes: Planner.routes(table), ownReadRelays: ownRelays,
        budget: budget,
        socketCap: 40))
    #expect(plan.relays.filter(ownRelays.contains).count == expected)
    #expect(Array(plan.relays.prefix(expected)) == Array(ownRelays.sorted().prefix(expected)), "no cover: by URL")
    #expect(plan.relays.count == budget, "the outbox cover gets the rest")
  }

  @Test func theOwnReadRelaysThatCoverTheMostFollowsComeFirst() {
    // Relay 13 covers three follows, 11 and 12 two each (a tie, by URL), 10 one, 14 none.
    let table = [0: [13, 11, 12], 1: [13, 11], 2: [13, 12], 3: [10], 4: [5]]
    let own = [10, 11, 12, 13, 14].map(Planner.relay)
    let plan = OutboxPlanner.plan(
      OutboxRequest(
        follows: Array(Planner.authors[0..<5]), routes: Planner.routes(table), ownReadRelays: own, budget: 6))
    #expect(Array(plan.relays.prefix(3)) == [Planner.relay(13), Planner.relay(11), Planner.relay(12)])
    // The outbox cover then brings authors 3 and 4 their first relay (10 is chosen as an outbox relay, not as own).
    #expect(Set(plan.relays.dropFirst(3)) == [Planner.relay(10), Planner.relay(5)])
    #expect(!plan.relays.contains(Planner.relay(14)))
    #expect(plan.unrouted.isEmpty)
  }

  @Test func fewerOwnReadRelaysThanHalfLeaveTheRestToTheOutboxCover() {
    let table = Dictionary(uniqueKeysWithValues: (0..<12).map { ($0, [$0]) })
    let plan = OutboxPlanner.plan(
      OutboxRequest(
        follows: Array(Planner.authors[0..<12]), routes: Planner.routes(table), ownReadRelays: [Planner.relay(99)],
        budget: 8))
    #expect(plan.relays.first == Planner.relay(99))
    #expect(plan.relays.count == 8)
    #expect(plan.covered == 7, "seven outbox relays, one author each")
  }

  @Test func ownRelaysModeIsNotCappedAtHalf() {
    let own = (0..<6).map { Planner.relay(300 + $0) }
    let plan = OutboxPlanner.plan(
      OutboxRequest(
        follows: Array(Planner.authors[0..<3]), routes: Planner.routes([0: [1], 1: [2], 2: [300]]), ownReadRelays: own,
        budget: 8, mode: .ownRelays))
    #expect(plan.relays == own)
    #expect(plan.relaysByAuthor[Planner.authors[0]] == own)
  }

  @Test func ownReadRelaysRespectTheSocketCap() {
    let own = (0..<6).map { Planner.relay(400 + $0) }
    let reserved: Set<RelayURL> = [Planner.relay(500), Planner.relay(501)]
    let plan = OutboxPlanner.plan(
      OutboxRequest(
        follows: Array(Planner.authors[0..<4]), routes: Planner.routes([0: [0], 1: [1], 2: [2], 3: [3]]),
        ownReadRelays: own, budget: 20, socketCap: 5, reservedSockets: reserved))
    // Three new sockets fit beside the two held: all three go to own relays (half of 20 is 10).
    #expect(plan.relays == Array(own.prefix(3)))
    #expect(Set(plan.relays).union(reserved).count == 5)
  }

  /// Stickiness (owner decision 2026-12-08): on a tie in coverage gain an open relay wins, then the URL.
  @Test func aTieInGainGoesToAnOpenRelay() {
    let table = [0: [0, 1], 1: [2, 3]]
    let follows = Array(Planner.authors[0..<2])
    let closed = OutboxPlanner.plan(
      OutboxRequest(follows: follows, routes: Planner.routes(table), budget: 2, redundancy: 1))
    #expect(closed.relays == [Planner.relay(0), Planner.relay(2)], "no open relay: by URL")
    let sticky = OutboxPlanner.plan(
      OutboxRequest(
        follows: follows, routes: Planner.routes(table), budget: 2, redundancy: 1,
        open: [Planner.relay(1), Planner.relay(3)]))
    #expect(sticky.relays == [Planner.relay(1), Planner.relay(3)])
    #expect(sticky.relaysByAuthor[Planner.authors[0]] == [Planner.relay(1)])
  }

  @Test func aHigherGainStillBeatsAnOpenRelay() {
    // Relay 5 brings two authors their first relay; relay 4 (open) only one.
    let table = [0: [4, 5], 1: [5], 2: [6]]
    let plan = OutboxPlanner.plan(
      OutboxRequest(
        follows: Array(Planner.authors[0..<3]), routes: Planner.routes(table), budget: 2, redundancy: 1,
        open: [Planner.relay(4)]))
    #expect(plan.relays == [Planner.relay(5), Planner.relay(6)])
    // On the second-relay count too: own relay 30 gives author 2 its first relay; relay 7 then brings author 0 a first
    // and author 2 a second relay, open relay 8 only author 1 a first one.
    let second = [0: [7], 1: [8], 2: [30, 7]]
    let other = OutboxPlanner.plan(
      OutboxRequest(
        follows: Array(Planner.authors[0..<3]), routes: Planner.routes(second), ownReadRelays: [Planner.relay(30)],
        budget: 2,
        open: [Planner.relay(8)]))
    #expect(other.relays == [Planner.relay(30), Planner.relay(7)])
  }

  @Test func ownReadRelaysOfEqualCoverPreferAnOpenOne() {
    let table = [0: [20, 21], 1: [22]]
    let own = [Planner.relay(20), Planner.relay(21), Planner.relay(23)]
    let plan = OutboxPlanner.plan(
      OutboxRequest(
        follows: Array(Planner.authors[0..<2]), routes: Planner.routes(table), ownReadRelays: own, budget: 2,
        open: [Planner.relay(21)]))
    // Half of 2 is 1: relays 20 and 21 each cover one follow; the open one is taken.
    #expect(plan.relays.first == Planner.relay(21))
  }

  @Test func degradedRelaysAreNeitherCandidatesNorOwnRelays() {
    let table = [0: [0, 1], 1: [2], 2: [3]]
    let request = OutboxRequest(
      follows: Array(Planner.authors[0..<3]), routes: Planner.routes(table),
      ownReadRelays: [Planner.relay(3), Planner.relay(4)],
      cannotServe: [Planner.relay(3)], budget: 10, unavailable: [Planner.relay(0), Planner.relay(2), Planner.relay(4)])
    let plan = OutboxPlanner.plan(request)
    #expect(plan.relays == [Planner.relay(1)])
    #expect(plan.relaysByAuthor[Planner.authors[0]] == [Planner.relay(1)])
    // Author 1's only relay is degraded: unreachable for now, not "cannot serve"; author 2's cannot serve.
    #expect(plan.unrouted == [Planner.authors[1]: .unreachable, Planner.authors[2]: .cannotServe])
    var own = request
    own.mode = .ownRelays
    #expect(OutboxPlanner.plan(own).relays.isEmpty, "the degraded own relay is left out in own-relays mode too")
  }

  /// Its relays all down, the author is listed, not a gap; its missing range is kept apart, for the row that leaves
  /// because of it and for when a relay connects again.
  @Test func anUnreachableAuthorIsListedNotAGap() {
    let routes = Planner.routes([0: [0], 1: [1]])
    let plan = OutboxPlanner.plan(
      OutboxRequest(
        follows: Array(Planner.authors[0..<2]), routes: routes, cannotServe: [Planner.relay(1)], budget: 4,
        unavailable: [Planner.relay(0)]))
    let report = GapReport.compute(
      plan: plan, routes: routes, coverage: CoverageSnapshot(kinds: [1, 6]), window: 100...200)
    #expect(report.missing.isEmpty, "no gap row while its relays are all down")
    #expect(report.unreachable[Planner.authors[0]] == [100...200])
    #expect(report.listed == [Planner.authors[0]: .unreachable, Planner.authors[1]: .cannotServe])
  }

  // MARK: - Degraded relays: their authors are unreachable for now, not outside the budget

  /// While one own relay runs, everybody is read there; with none, all of them wait for one.
  @Test func ownRelaysModeListsAuthorsAsUnreachableOnceEveryOwnRelayIsDegraded() {
    let own = [Planner.relay(0), Planner.relay(1)]
    let routes = Planner.routes([0: [0, 1], 1: [0, 1], 2: [0, 1]])
    let follows = Array(Planner.authors[0..<3])
    for degraded in [Set([Planner.relay(0)]), Set(own)] {
      let plan = OutboxPlanner.plan(
        OutboxRequest(
          follows: follows, routes: routes, ownReadRelays: own, budget: 8, mode: .ownRelays, unavailable: degraded))
      let allDown = degraded.count == 2
      #expect(plan.unrouted == (allDown ? Dictionary(uniqueKeysWithValues: follows.map { ($0, .unreachable) }) : [:]))
      let report = GapReport.compute(
        plan: plan, routes: routes, coverage: CoverageSnapshot(kinds: [1, 6]), window: 100...200)
      #expect(report.unreachable[Planner.authors[0]] == (allDown ? [100...200] : nil), "kept for when one connects")
      #expect(report.rows == (allDown ? [] : [100...200]))
    }
  }

  @Test func anAuthorWhoseOtherRelayTheBudgetLeftOutIsUnreachable() {
    // Relay 7 serves authors 1 and 2 and takes the only slot; author 0's relay 8 is degraded and its relay 9 does not
    // fit in the budget.
    let routes = Planner.routes([0: [8, 9], 1: [7], 2: [7]])
    let plan = OutboxPlanner.plan(
      OutboxRequest(
        follows: Array(Planner.authors[0..<3]), routes: routes, budget: 1, unavailable: [Planner.relay(8)]))
    #expect(plan.relays == [Planner.relay(7)])
    #expect(plan.unrouted == [Planner.authors[0]: .unreachable])
    let report = GapReport.compute(
      plan: plan, routes: routes, coverage: CoverageSnapshot(kinds: [1, 6]), window: 100...200)
    #expect(report.unreachable[Planner.authors[0]] == [100...200])
    #expect(report.listed == [Planner.authors[0]: .unreachable])
    // Without the degraded relay the same author is simply outside the budget.
    let healthy = OutboxPlanner.plan(
      OutboxRequest(
        follows: Array(Planner.authors[0..<3]), routes: Planner.routes([0: [9], 1: [7], 2: [7]]), budget: 1))
    #expect(healthy.unrouted == [Planner.authors[0]: .outsideBudget])
  }

  /// Home holds the last place, and somebody of the timeline beside it is read nowhere. Once Home gives the place up,
  /// they are read.
  @Test func aPlaceHomeGivesUpIsTaken() {
    var config = SyncFixtures.config
    config.budget.socketCap = 2
    var driver = SyncDriver(config: config)
    var setup = SyncFixtures.setup([0: [SyncFixtures.relayA], 1: [SyncFixtures.relayB]])
    setup.reservedSockets = [SyncFixtures.relayC]
    driver.send(.start(setup))
    #expect(driver.machine.plan.relays.count == 1)
    driver.send(.othersRead([]))
    #expect(Set(driver.machine.plan.relays) == [SyncFixtures.relayA, SyncFixtures.relayB])
  }
}
