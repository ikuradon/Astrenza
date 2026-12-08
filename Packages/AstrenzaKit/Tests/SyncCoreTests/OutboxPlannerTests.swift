import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import Testing

@testable import SyncCore

/// The outbox planner (decision 0002, S1, R8/R9): greedy set cover with redundancy under the budget and the socket cap,
/// own read relays, own-relays mode, the resume order and the share covered. Synthetic keys and example hosts (R12).
struct OutboxPlannerTests {
  static let authors = (0..<40).map { TestSigner(label: "planner-author-\($0)").publicKey }
  static func relay(_ index: Int) -> RelayURL { RelayURL("wss://planner.example/\(index)") }

  static func routes(_ table: [Int: [Int]]) -> [PublicKey: AuthorRoute] {
    var routes: [PublicKey: AuthorRoute] = [:]
    for (author, relays) in table {
      routes[authors[author]] = AuthorRoute(author: authors[author], relays: relays.map(relay), source: .relayList)
    }
    return routes
  }

  @Test func eachAuthorGetsTwoRelaysWhenTheBudgetAllows() {
    let table = [0: [0, 1, 2], 1: [1, 2], 2: [2, 3], 3: [4]]
    let plan = OutboxPlanner.plan(
      OutboxRequest(follows: Array(Self.authors[0..<4]), routes: Self.routes(table), budget: 10))
    for (author, relays) in table {
      #expect(plan.relaysByAuthor[Self.authors[author]]?.count == min(2, relays.count), "author \(author)")
    }
    #expect(plan.unrouted.isEmpty)
    #expect(plan.coveredShare == 1)
    // Relay 2 brings three authors their first relay: it is chosen first.
    #expect(plan.relays.first == Self.relay(2))
    for (relay, authors) in plan.authorsByRelay {
      #expect(authors.allSatisfy { plan.relaysByAuthor[$0]?.contains(relay) == true })
    }
  }

  @Test func aTightBudgetLeavesAuthorsOutsideItAndCountsTheShare() {
    let table = [0: [0], 1: [0], 2: [1], 3: [2], 4: [3, 4]]
    let plan = OutboxPlanner.plan(
      OutboxRequest(follows: Array(Self.authors[0..<5]), routes: Self.routes(table), budget: 2))
    #expect(plan.relays == [Self.relay(0), Self.relay(1)])
    #expect(plan.unrouted == [Self.authors[3]: .outsideBudget, Self.authors[4]: .outsideBudget])
    #expect(plan.covered == 3)
    #expect(plan.coveredShare == 0.6)
  }

  @Test func reasonsForAuthorsWithoutARelay() {
    var routes = Self.routes([0: [0], 1: [1, 2]])
    routes[Self.authors[2]] = AuthorRoute(author: Self.authors[2], relays: [], source: .bootstrap)
    let plan = OutboxPlanner.plan(
      OutboxRequest(
        follows: Array(Self.authors[0..<4]), routes: routes, cannotServe: [Self.relay(1), Self.relay(2)], budget: 5))
    #expect(
      plan.unrouted == [Self.authors[1]: .cannotServe, Self.authors[2]: .noRoute, Self.authors[3]: .noRoute])
    #expect(plan.relays == [Self.relay(0)])
  }

  @Test func ownReadRelaysComeFirstAndCountTowardTheBudget() {
    let table = [0: [0, 9], 1: [1], 2: [2]]
    let plan = OutboxPlanner.plan(
      OutboxRequest(
        follows: Array(Self.authors[0..<3]), routes: Self.routes(table), ownReadRelays: [Self.relay(9), Self.relay(8)],
        budget: 3))
    // Half of 3 is 1: the own relay that covers a follow (9) is taken, the other (8) is left out; the outbox cover gets
    // the other two slots and brings authors 1 and 2 their first relay, not author 0 a second one.
    #expect(plan.relays == [Self.relay(9), Self.relay(1), Self.relay(2)])
    #expect(plan.authorsByRelay[Self.relay(8)] == nil)
    #expect(plan.relaysByAuthor[Self.authors[0]] == [Self.relay(9)])
    #expect(plan.unrouted.isEmpty)
  }

  /// Variant A (owner decision 2026-12-08, S1): own read relays take at most floor(budget / 2) slots.
  @Test(arguments: [(8, 6, 4), (20, 12, 10), (20, 30, 10), (7, 5, 3), (1, 3, 0)])
  func ownReadRelaysAreCappedAtHalfTheBudget(budget: Int, own: Int, expected: Int) {
    let ownRelays = (0..<own).map { Self.relay(200 + $0) }
    let table = Dictionary(uniqueKeysWithValues: (0..<30).map { ($0, [$0]) })
    let plan = OutboxPlanner.plan(
      OutboxRequest(
        follows: Array(Self.authors[0..<30]), routes: Self.routes(table), ownReadRelays: ownRelays, budget: budget,
        socketCap: 40))
    #expect(plan.relays.filter(ownRelays.contains).count == expected)
    #expect(Array(plan.relays.prefix(expected)) == Array(ownRelays.sorted().prefix(expected)), "no cover: by URL")
    #expect(plan.relays.count == budget, "the outbox cover gets the rest")
  }

  @Test func theOwnReadRelaysThatCoverTheMostFollowsComeFirst() {
    // Relay 13 covers three follows, 11 and 12 two each (a tie, by URL), 10 one, 14 none.
    let table = [0: [13, 11, 12], 1: [13, 11], 2: [13, 12], 3: [10], 4: [5]]
    let own = [10, 11, 12, 13, 14].map(Self.relay)
    let plan = OutboxPlanner.plan(
      OutboxRequest(follows: Array(Self.authors[0..<5]), routes: Self.routes(table), ownReadRelays: own, budget: 6))
    #expect(Array(plan.relays.prefix(3)) == [Self.relay(13), Self.relay(11), Self.relay(12)])
    // The outbox cover then brings authors 3 and 4 their first relay (10 is chosen as an outbox relay, not as own).
    #expect(Set(plan.relays.dropFirst(3)) == [Self.relay(10), Self.relay(5)])
    #expect(!plan.relays.contains(Self.relay(14)))
    #expect(plan.unrouted.isEmpty)
  }

  @Test func fewerOwnReadRelaysThanHalfLeaveTheRestToTheOutboxCover() {
    let table = Dictionary(uniqueKeysWithValues: (0..<12).map { ($0, [$0]) })
    let plan = OutboxPlanner.plan(
      OutboxRequest(
        follows: Array(Self.authors[0..<12]), routes: Self.routes(table), ownReadRelays: [Self.relay(99)], budget: 8))
    #expect(plan.relays.first == Self.relay(99))
    #expect(plan.relays.count == 8)
    #expect(plan.covered == 7, "seven outbox relays, one author each")
  }

  @Test func ownRelaysModeIsNotCappedAtHalf() {
    let own = (0..<6).map { Self.relay(300 + $0) }
    let plan = OutboxPlanner.plan(
      OutboxRequest(
        follows: Array(Self.authors[0..<3]), routes: Self.routes([0: [1], 1: [2], 2: [300]]), ownReadRelays: own,
        budget: 8, mode: .ownRelays))
    #expect(plan.relays == own)
    #expect(plan.relaysByAuthor[Self.authors[0]] == own)
  }

  @Test func ownReadRelaysRespectTheSocketCap() {
    let own = (0..<6).map { Self.relay(400 + $0) }
    let reserved: Set<RelayURL> = [Self.relay(500), Self.relay(501)]
    let plan = OutboxPlanner.plan(
      OutboxRequest(
        follows: Array(Self.authors[0..<4]), routes: Self.routes([0: [0], 1: [1], 2: [2], 3: [3]]),
        ownReadRelays: own, budget: 20, socketCap: 5, reservedSockets: reserved))
    // Three new sockets fit beside the two held: all three go to own relays (half of 20 is 10).
    #expect(plan.relays == Array(own.prefix(3)))
    #expect(Set(plan.relays).union(reserved).count == 5)
  }

  /// Stickiness (owner decision 2026-12-08): on a tie in coverage gain an open relay wins, then the URL.
  @Test func aTieInGainGoesToAnOpenRelay() {
    let table = [0: [0, 1], 1: [2, 3]]
    let follows = Array(Self.authors[0..<2])
    let closed = OutboxPlanner.plan(
      OutboxRequest(follows: follows, routes: Self.routes(table), budget: 2, redundancy: 1))
    #expect(closed.relays == [Self.relay(0), Self.relay(2)], "no open relay: by URL")
    let sticky = OutboxPlanner.plan(
      OutboxRequest(
        follows: follows, routes: Self.routes(table), budget: 2, redundancy: 1, open: [Self.relay(1), Self.relay(3)]))
    #expect(sticky.relays == [Self.relay(1), Self.relay(3)])
    #expect(sticky.relaysByAuthor[Self.authors[0]] == [Self.relay(1)])
  }

  @Test func aHigherGainStillBeatsAnOpenRelay() {
    // Relay 5 brings two authors their first relay; relay 4 (open) only one.
    let table = [0: [4, 5], 1: [5], 2: [6]]
    let plan = OutboxPlanner.plan(
      OutboxRequest(
        follows: Array(Self.authors[0..<3]), routes: Self.routes(table), budget: 2, redundancy: 1,
        open: [Self.relay(4)]))
    #expect(plan.relays == [Self.relay(5), Self.relay(6)])
    // On the second-relay count too: own relay 30 gives author 2 its first relay; relay 7 then brings author 0 a first
    // and author 2 a second relay, open relay 8 only author 1 a first one.
    let second = [0: [7], 1: [8], 2: [30, 7]]
    let other = OutboxPlanner.plan(
      OutboxRequest(
        follows: Array(Self.authors[0..<3]), routes: Self.routes(second), ownReadRelays: [Self.relay(30)], budget: 2,
        open: [Self.relay(8)]))
    #expect(other.relays == [Self.relay(30), Self.relay(7)])
  }

  @Test func ownReadRelaysOfEqualCoverPreferAnOpenOne() {
    let table = [0: [20, 21], 1: [22]]
    let own = [Self.relay(20), Self.relay(21), Self.relay(23)]
    let plan = OutboxPlanner.plan(
      OutboxRequest(
        follows: Array(Self.authors[0..<2]), routes: Self.routes(table), ownReadRelays: own, budget: 2,
        open: [Self.relay(21)]))
    // Half of 2 is 1: relays 20 and 21 each cover one follow; the open one is taken.
    #expect(plan.relays.first == Self.relay(21))
  }

  @Test func theSocketCapCountsSocketsHeldForDiscovery() {
    let table = [0: [0], 1: [1], 2: [2], 3: [3]]
    let reserved: Set<RelayURL> = [Self.relay(3), Self.relay(7)]
    let plan = OutboxPlanner.plan(
      OutboxRequest(
        follows: Array(Self.authors[0..<4]), routes: Self.routes(table), budget: 10, socketCap: 3,
        reservedSockets: reserved))
    // One new socket fits beside the two held; relay 3 is held already and costs none.
    #expect(Set(plan.relays) == [Self.relay(0), Self.relay(3)])
    #expect(Set(plan.relays).union(reserved).count <= 3)
  }

  @Test func ownRelaysModeReadsEveryFollowFromTheOwnReadRelays() {
    let table = [0: [0, 9], 1: [1], 2: [8]]
    let request = OutboxRequest(
      follows: Array(Self.authors[0..<3]), routes: Self.routes(table), ownReadRelays: [Self.relay(9), Self.relay(8)],
      budget: 20, mode: .ownRelays)
    let plan = OutboxPlanner.plan(request)
    #expect(plan.relays == [Self.relay(8), Self.relay(9)])
    #expect(plan.authorsByRelay[Self.relay(9)] == Array(Self.authors[0..<3]).sorted())
    #expect(plan.unrouted == [Self.authors[1]: .outsideMode])
    var noOwn = request
    noOwn.ownReadRelays = []
    let empty = OutboxPlanner.plan(noOwn)
    #expect(empty.relays.isEmpty && empty.unrouted.count == 3 && empty.coveredShare == 0)
  }

  @Test func mobileDataModeLowersTheBudget() {
    let table = Dictionary(uniqueKeysWithValues: (0..<30).map { ($0, [$0]) })
    let request = OutboxRequest(
      follows: Array(Self.authors[0..<30]), routes: Self.routes(table), budget: OutboxBudget(), mobileData: true)
    #expect(request.budget == 8)
    #expect(OutboxPlanner.plan(request).relays.count == 8)
    #expect(
      OutboxPlanner.plan(
        OutboxRequest(
          follows: Array(Self.authors[0..<30]), routes: Self.routes(table), budget: OutboxBudget())
      ).relays.count == 20)
  }

  @Test(arguments: Array(UInt64(1)...20))
  func thePlanIgnoresInputOrder(seed: UInt64) {
    var random = SeededRandom(seed: seed)
    let request = Self.randomRequest(&random)
    var shuffled = request
    shuffled.follows = request.follows.shuffled(using: &random)
    shuffled.routes = request.routes.mapValues { route in
      AuthorRoute(author: route.author, relays: route.relays.shuffled(using: &random), source: route.source)
    }
    shuffled.ownReadRelays = request.ownReadRelays.shuffled(using: &random)
    let plan = OutboxPlanner.plan(request)
    let other = OutboxPlanner.plan(shuffled)
    #expect(OutboxPlanner.plan(request) == plan, "seed \(seed): not repeatable")
    #expect(other.relaysByAuthor == plan.relaysByAuthor, "seed \(seed)")
    #expect(other.unrouted == plan.unrouted, "seed \(seed)")
    #expect(Set(other.relays) == Set(plan.relays), "seed \(seed)")
  }

  /// Property (seeds 1-20, tight budgets): no author is read from more relays than the redundancy, every assignment is
  /// one of the author's usable route relays, the budget and the socket cap hold, and the reasons and share agree.
  @Test(arguments: Array(UInt64(1)...20))
  func noAuthorHasMoreThanTheRedundancyUnderATightBudget(seed: UInt64) {
    var random = SeededRandom(seed: seed)
    let request = Self.randomRequest(&random)
    let plan = OutboxPlanner.plan(request)
    #expect(plan.relays.count <= request.budget, "seed \(seed)")
    #expect(
      Set(plan.relays).union(request.reservedSockets).count <= max(request.socketCap, request.reservedSockets.count))
    for author in request.follows {
      let assigned = plan.relaysByAuthor[author] ?? []
      #expect(assigned.count <= request.redundancy, "seed \(seed): \(assigned.count) relays")
      let usable = (request.routes[author]?.relays ?? []).filter { !request.cannotServe.contains($0) }
      #expect(assigned.allSatisfy(usable.contains), "seed \(seed): a relay outside the route")
      #expect(assigned.isEmpty == (plan.unrouted[author] != nil), "seed \(seed)")
      if assigned.count < min(request.redundancy, usable.count) {
        // An author short of its redundancy has no usable relay left that the plan could still take.
        #expect(
          plan.relays.count == request.budget || !usable.contains { !plan.relays.contains($0) }
            || Set(plan.relays).union(request.reservedSockets).count >= request.socketCap, "seed \(seed)")
      }
    }
    #expect(plan.covered == request.follows.count - plan.unrouted.count)
    // Variant A: the own read relays chosen as own take at most half the budget; any other own relay in the plan was
    // chosen by the cover and reads at least one author.
    let share = OutboxPlanner.ownRelayShare(budget: request.budget)
    let ownPicked = OutboxPlanner.ownRelaysForOutbox(request, follows: request.follows)
    #expect(ownPicked.count <= share, "seed \(seed)")
    let ownOnly = plan.relays.filter { (plan.authorsByRelay[$0] ?? []).isEmpty }
    #expect(ownOnly.count <= share, "seed \(seed): \(ownOnly.count) own relays without authors")
    let taken = ownPicked.filter(plan.relays.contains)
    #expect(taken == Array(ownPicked.prefix(taken.count)), "seed \(seed)")
    #expect(Array(plan.relays.prefix(taken.count)) == taken, "seed \(seed): the own relays come first")
    for relay in plan.relays where request.ownReadRelays.contains(relay) && !ownPicked.contains(relay) {
      #expect(!(plan.authorsByRelay[relay] ?? []).isEmpty, "seed \(seed): own relay \(relay) beyond the share")
    }
  }

  @Test func burstOrderReachesTheMostAuthorsFirst() {
    let table = [0: [0, 1], 1: [1, 2], 2: [2, 3], 3: [3], 4: [0]]
    let plan = OutboxPlanner.plan(
      OutboxRequest(follows: Array(Self.authors[0..<5]), routes: Self.routes(table), budget: 10))
    let order = OutboxPlanner.burstOrder(plan, budget: 2)
    #expect(Set(order) == Set(plan.relays) && order.count == plan.relays.count)
    let firstWave = Set(order.prefix(2).flatMap { plan.authorsByRelay[$0] ?? [] })
    #expect(firstWave.count == 4)
  }

  static func randomRequest(_ random: inout SeededRandom) -> OutboxRequest {
    let relayCount = Int(random.int64(in: 5...30))
    var routes: [PublicKey: AuthorRoute] = [:]
    for author in authors {
      let count = Int(random.int64(in: 0...6))
      let relays = (0..<count).map { _ in relay(Int(random.int64(in: 0...Int64(relayCount - 1)))) }
      routes[author] = AuthorRoute(author: author, relays: RouteDiscovery.unique(relays), source: .relayList)
    }
    let cannotServe = Set((0..<relayCount).filter { _ in random.int64(in: 0...9) == 0 }.map(relay))
    let own = (0..<Int(random.int64(in: 0...3))).map { _ in relay(Int(random.int64(in: 0...Int64(relayCount - 1)))) }
    let reserved = Set((0..<Int(random.int64(in: 0...3))).map { relay(100 + $0) })
    let open = Set((0..<relayCount).filter { _ in random.int64(in: 0...3) == 0 }.map(relay))
    return OutboxRequest(
      follows: authors, routes: routes, ownReadRelays: RouteDiscovery.unique(own), cannotServe: cannotServe,
      budget: Int(random.int64(in: 1...8)), redundancy: Int(random.int64(in: 1...3)),
      socketCap: Int(random.int64(in: 3...12)), reservedSockets: reserved, open: open)
  }
}
