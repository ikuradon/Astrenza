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

  /// Which bootstrap relays somebody without any relay list writes to is not known, so all of them that are read anyway
  /// are asked. That chooses no relay: relay 5 is left out though the budget has room for it.
  @Test func somebodyWithoutARelayListIsReadFromEveryBootstrapRelayOfThePlan() {
    let table = [0: [0, 1], 1: [2, 3], 2: [1, 2]]
    let bootstrap = [0, 1, 2, 3, 5].map(Self.relay)
    let (listed, unlisted) = (Array(Self.authors[0..<3]), Self.authors[3])
    func plan(_ source: RouteSource) -> OutboxPlan {
      var routes = Self.routes(table)
      routes[unlisted] = AuthorRoute(author: unlisted, relays: bootstrap, source: source)
      return OutboxPlanner.plan(OutboxRequest(follows: listed + [unlisted], routes: routes, budget: 10))
    }
    let (withList, without) = (plan(.relayList), plan(.bootstrap))
    #expect(withList.relaysByAuthor[unlisted]?.count == 2)
    #expect(Set(without.relaysByAuthor[unlisted] ?? []) == Set([0, 1, 2, 3].map(Self.relay)))
    #expect(without.relays == withList.relays)
    for author in listed {
      #expect(without.relaysByAuthor[author] == withList.relaysByAuthor[author])
      #expect(without.relaysByAuthor[author]?.count == 2)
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
    #expect(plan.unrouted.isEmpty, "whoever writes elsewhere is asked for here all the same")
    var noOwn = request
    noOwn.ownReadRelays = []
    let empty = OutboxPlanner.plan(noOwn)
    #expect(empty.relays.isEmpty && empty.coveredShare == 0)
    #expect(Set(empty.unrouted.values) == [.noRoute] && empty.unrouted.count == 3)
  }

  // MARK: - How many relays

  /// `people` people with two relays of their own each.
  static func apart(_ people: Int) -> [PublicKey: AuthorRoute] {
    let table = (0..<people).map { ($0, [2 * $0, 2 * $0 + 1]) }
    let keys = (0..<people).map { TestSigner(label: "planner-apart-\($0)").publicKey }
    return Dictionary(
      uniqueKeysWithValues: table.map { index, relays in
        (keys[index], AuthorRoute(author: keys[index], relays: relays.map(relay), source: .relayList))
      })
  }

  /// On any network: until everybody has two, and no relay more, though people name others.
  @Test(arguments: [false, true])
  func everybodyIsReadFromTwoRelays(mobileData: Bool) {
    let routes = Self.apart(25).mapValues { route in
      AuthorRoute(
        author: route.author, relays: route.relays + [Self.relay(100), Self.relay(101)], source: route.source)
    }
    let shared = OutboxPlanner.plan(
      OutboxRequest(follows: Array(routes.keys), routes: routes, budget: OutboxBudget(), mobileData: mobileData))
    #expect(shared.relays == [Self.relay(100), Self.relay(101)], "two everybody names are enough")
    let own = Self.apart(25)
    let plan = OutboxPlanner.plan(
      OutboxRequest(follows: Array(own.keys), routes: own, budget: OutboxBudget(), mobileData: mobileData))
    #expect(plan.relays.count == 50 && plan.relaysByAuthor.values.allSatisfy { $0.count == 2 })
  }

  @Test func theChoiceEndsAtSixtyRelays() {
    let routes = Self.apart(40)
    let plan = OutboxPlanner.plan(OutboxRequest(follows: Array(routes.keys), routes: routes, budget: OutboxBudget()))
    #expect(plan.relays.count == 60 && plan.unrouted.isEmpty, "everybody has one first")
  }

  /// The user's limit, "My relays only" and Low Data Mode; the network says which of the two numbers counts.
  @Test func fewerRelaysAreReadWhereTheUserWantsIt() {
    var limited = OutboxBudget()
    (limited.isLimited, limited.relays, limited.mobileData) = (true, 12, 4)
    let usual = OutboxBudget()
    #expect(limited.relays(mobileData: false) == 12 && limited.relays(mobileData: true) == 4)
    #expect(usual.relays(mobileData: false) == 60 && usual.relays(mobileData: true) == 60)
    #expect(usual.relays(mobileData: false, mode: .ownRelays) == 20)
    #expect(usual.relays(mobileData: true, mode: .ownRelays) == 8)
    #expect(usual.relays(mobileData: false, savesData: true) == 20)
    #expect(usual.relays(mobileData: true, savesData: true) == 8)
    let routes = Self.apart(40)
    let request = OutboxRequest(follows: Array(routes.keys), routes: routes, budget: limited, mobileData: true)
    #expect(OutboxPlanner.plan(request).relays.count == 4)
  }

  /// A relay that is gone takes nobody's place, and who has no other is read as somebody without a relay list.
  @Test func aRelayThatIsGoneIsNotChosen() {
    let table = [0: [0, 1, 2], 1: [0, 1, 2], 2: [0], 3: [5]]
    var request = OutboxRequest(
      follows: Array(Self.authors[0..<4]), routes: Self.routes(table), ownReadRelays: [Self.relay(8)], budget: 10)
    #expect(OutboxPlanner.plan(request).relaysByAuthor[Self.authors[2]] == [Self.relay(0)])
    (request.gone, request.fallback) = ([Self.relay(0)], [Self.relay(8), Self.relay(9)])
    let plan = OutboxPlanner.plan(request)
    #expect(!plan.relays.contains(Self.relay(0)) && plan.unrouted.isEmpty)
    #expect(Set(plan.relaysByAuthor[Self.authors[0]] ?? []) == [Self.relay(1), Self.relay(2)])
    #expect(Set(plan.relaysByAuthor[Self.authors[2]] ?? []) == [Self.relay(8), Self.relay(9)])
    #expect(plan.relaysByAuthor[Self.authors[3]] == [Self.relay(5)])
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
      let usable = (request.routes[author]?.relays ?? []).filter(request.isCandidate)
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

  /// The own relay nobody writes to, those of three and two people, and the one chosen first of those of one.
  @Test func theRelaysOfMostPeopleAreAskedFirstAfterTheOwn() {
    let table = [0: [0, 1], 1: [0, 1], 2: [0, 2], 3: [3]]
    let plan = OutboxPlanner.plan(
      OutboxRequest(
        follows: Array(Self.authors[0..<4]), routes: Self.routes(table), ownReadRelays: [Self.relay(9)], budget: 10))
    #expect(OutboxPlanner.burstOrder(plan, own: [Self.relay(9)]) == [9, 0, 1, 3, 2].map(Self.relay))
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
    let degraded = Set((0..<relayCount).filter { _ in random.int64(in: 0...9) == 0 }.map(relay))
    return OutboxRequest(
      follows: authors, routes: routes, ownReadRelays: RouteDiscovery.unique(own), cannotServe: cannotServe,
      budget: Int(random.int64(in: 1...8)), redundancy: Int(random.int64(in: 1...3)),
      socketCap: Int(random.int64(in: 3...12)), reservedSockets: reserved, open: open, unavailable: degraded)
  }
}
