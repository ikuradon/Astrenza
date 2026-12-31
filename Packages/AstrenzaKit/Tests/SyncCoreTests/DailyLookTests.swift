import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// What the daily look asks and learns (docs/spec.md, "Relays and data"); the world scenarios show the rest.
struct DailyLookTests {
  typealias Fix = SyncFixtures
  typealias Find = LearnedRelays.Find

  static let bootstrap = RelayURL("wss://sync-bootstrap.example")
  static let author = Fix.authors[0].publicKey

  /// Author 0 writes to relay A. The app has been open for a minute, and `quiet` wrote nothing for three days.
  static func looking(quiet: Set<PublicKey> = [], limit: Int? = nil, notes: [Event] = []) -> SyncDriver {
    var config = Fix.config
    config.looks = true
    if let limit { (config.budget.relays, config.budget.isLimited) = (limit, true) }
    var driver = SyncDriver(config: config)
    driver.relayEvents[Fix.relayA] = notes
    var setup = Fix.setup([0: [Fix.relayA], 1: [Fix.relayA]])
    setup.fallback = [bootstrap]
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    driver.send(.start(setup))
    driver.send(.meteredPath(false))
    driver.now = .zero + .seconds(60)
    driver.autoAnswer = false
    driver.send(.timer(.look))
    driver.send(.look(.quiet(quiet)))
    return driver
  }

  static func asked(_ driver: SyncDriver) -> [(relay: RelayURL, filter: Filter)] {
    driver.submitted(.fetch).filter { DailyLook.isRequest($0.1.id) }.compactMap { relay, spec in
      spec.filters.first.map { (relay, $0) }
    }
  }

  /// Who wrote nothing for three days is asked for three days back, on the bootstrap relays as well.
  @Test func quietPeopleAreLookedForFurtherBackAndOnABootstrapRelay() throws {
    var driver = Self.looking(quiet: [Self.author])
    while let page = driver.pending.keys.min(by: { $0.raw < $1.raw }) { driver.answer(page) }
    let asked = Self.asked(driver)
    let day = Fix.now - 86_400
    #expect(Set(asked.map(\.relay)) == [Fix.relayA, Self.bootstrap])
    for (relay, filter) in asked {
      let isQuiet = filter.authors == [Self.author]
      #expect(filter.since == (isQuiet ? day - 2 * 86_400 : day) && filter.limit == 500)
      #expect(isQuiet || relay == Fix.relayA && filter.authors == [Fix.authors[1].publicKey])
    }
    #expect(driver.machine.look.kept.ended == Fix.now && driver.recorded.allSatisfy { $0.relay != Self.bootstrap })
  }

  /// With a limit of the user's no relay is connected to for it.
  @Test func withALimitOnlyOpenRelaysAreAsked() {
    var driver = Self.looking(quiet: [Self.author], limit: 5)
    while let page = driver.pending.keys.min(by: { $0.raw < $1.raw }) { driver.answer(page) }
    #expect(Set(Self.asked(driver).map(\.relay)) == [Fix.relayA])
  }

  /// The user's question goes first: the look stops on that relay, and goes on below what it had.
  @Test func aQuestionOfTheUsersGoesFirst() throws {
    var driver = Self.looking(notes: Fix.notes(0, count: 700, newest: Fix.now - 3600))
    let first = try #require(driver.pending.first { DailyLook.isRequest($0.key) }?.key)
    driver.answer(first)
    let second = try #require(driver.pending.first { DailyLook.isRequest($0.key) })
    let page = QuerySpec(authors: [Self.author], kinds: [1], since: 0)
    driver.send(.query(.start(QueryID(1), page, lists: [], coverage: ShapeCoverage())))
    #expect(driver.cancelled.contains(second.key) && !driver.pending.keys.contains(where: DailyLook.isRequest))
    while let own = driver.pending.first(where: { !DailyLook.isRequest($0.key) }) { driver.answer(own.key) }
    let next = try #require(driver.pending.first { DailyLook.isRequest($0.key) })
    let until = try #require(next.value.spec.filters.first?.until)
    #expect(until < Fix.now - 3600 - 400 * 30, "not from the top again")
    while let page = driver.pending.keys.first { driver.answer(page) }
    #expect(driver.stored.count == 700 && driver.machine.look.kept.ended == Fix.now)
  }

  // MARK: - What it learns

  static func plan(learned: [PublicKey: RelayURL] = [:], budget: Int = 60) -> OutboxPlan {
    var request = OutboxRequest(
      follows: [author, Fix.authors[1].publicKey],
      routes: Fix.routes([0: [Fix.relayA], 1: [Fix.relayB]]), budget: budget)
    request.learned = learned
    return OutboxPlanner.plan(request)
  }

  static func find(_ number: Int, on relay: RelayURL, age: Int64 = 7200) -> Find {
    let note = Fix.authors[0].sign(createdAt: Fix.now - age, kind: 1, content: "find \(number)")
    return Find(id: note.id, author: author, createdAt: note.createdAt, relay: relay)
  }

  /// One relay for each person, the one with the most posts that none of theirs has; never for what may still arrive.
  @Test func theRelayWithTheMostPostsNobodyElseHasIsLearned() {
    let finds = [Self.find(0, on: Fix.relayB), Self.find(1, on: Fix.relayC), Self.find(2, on: Fix.relayC)]
    let known = Self.find(3, on: Self.bootstrap)
    var learned = LearnedRelays()
    let fresh = (4..<9).map { Self.find($0, on: Self.bootstrap, age: 3000) }
    let holders = { (id: EventID) -> Set<RelayURL> in id == known.id ? [Fix.relayA, Self.bootstrap] : [] }
    learned.learn(
      from: finds + fresh + [known, known], plan: Self.plan(), at: Fix.now, recent: { _ in [] }, holders: holders)
    #expect(learned.relays == [Self.author: Fix.relayC])

    let plan = Self.plan(learned: learned.relays)
    #expect(plan.relaysByAuthor[Self.author] == [Fix.relayA, Fix.relayC])
    #expect(Self.plan(learned: learned.relays, budget: 2).relays.count == 2, "it takes no place beyond a limit")
    #expect(Self.plan(learned: [Self.author: Fix.relayB], budget: 2).relaysByAuthor[Self.author]?.count == 2)

    // It stays for 30 days after the last post that only that relay had.
    let month = LearnedRelays.stay
    let old = finds[1].id
    learned.learn(
      from: [], plan: plan, at: Fix.now + month - 1, recent: { _ in [old] }, holders: { _ in [Fix.relayC] })
    learned.learn(from: [], plan: plan, at: Fix.now + month + 1, recent: { _ in [] }, holders: { _ in [] })
    #expect(learned.relays == [Self.author: Fix.relayC])
    learned.learn(from: [], plan: plan, at: Fix.now + 2 * month, recent: { _ in [] }, holders: { _ in [] })
    #expect(learned.entries.isEmpty)
  }
}
