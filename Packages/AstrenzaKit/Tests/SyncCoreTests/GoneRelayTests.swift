import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// Relays that do not open for a day (docs/spec.md, "Relays and data"), and those that wait for a steady network.
struct GoneRelayTests {
  typealias Fix = SyncFixtures

  static let hour: Int64 = 3600
  static let bootstrap = RelayURL("wss://sync-bootstrap.example")

  static func failing(_ failures: Int) -> RelayStatus {
    var status = SyncDriver.status(.waiting)
    status.failures = failures
    return status
  }

  /// Author 0 writes to relay A alone, author 1 to relay B, which opens.
  static func driver(gone: GoneRelays = GoneRelays()) -> SyncDriver {
    var driver = SyncDriver()
    var setup = Fix.setup([0: [Fix.relayA], 1: [Fix.relayB, bootstrap]])
    (setup.gone, setup.fallback) = (gone, [bootstrap])
    driver.send(.start(setup))
    return driver
  }

  static func wait(_ driver: inout SyncDriver, hours: Int64) {
    driver.unix += hours * hour
    pass(.hours(hours), &driver)
  }

  static func pass(_ time: Interval, _ driver: inout SyncDriver) {
    let now = driver.now
    driver.now = now + time
  }

  static func kept(_ driver: SyncDriver) -> GoneRelays? {
    driver.reports.compactMap { if case .gone(let relays) = $0 { relays } else { nil } }.last
  }

  /// The first and the last failure lie a day apart, with another relay open each time: author 0 is read from the
  /// bootstrap relay then, and from their own again as soon as that opens.
  @Test func aRelayThatDoesNotOpenForADayIsGoneUntilItOpens() throws {
    let author = Fix.authors[0].publicKey
    var driver = Self.driver()
    driver.send(.relayStatus(Fix.relayB, SyncDriver.status(.open)))
    driver.send(.relayStatus(Fix.relayA, Self.failing(1)))
    Self.wait(&driver, hours: 19)
    driver.send(.relayStatus(Fix.relayA, Self.failing(2)))
    #expect(driver.machine.gone.isEmpty)
    Self.wait(&driver, hours: 1)
    driver.send(.relayStatus(Fix.relayA, Self.failing(3)))
    #expect(driver.machine.gone == [Fix.relayA])
    driver.send(.timer(.replan))
    #expect(driver.machine.plan.relaysByAuthor[author] == [Self.bootstrap])
    #expect(driver.machine.plan.unrouted.isEmpty && driver.machine.routes[author]?.relays == [Fix.relayA])

    // Kept over a launch: not tried again within the day, and then once.
    var next = Self.driver(gone: try #require(Self.kept(driver)))
    next.autoAnswer = false
    (next.unix, next.now) = (driver.unix + 10 * Self.hour, .zero + .hours(1))
    next.send(.relayStatus(Fix.relayB, SyncDriver.status(.open)))
    #expect(!next.submitted(.fetch).contains { $0.0 == Fix.relayA })
    Self.wait(&next, hours: 10)
    while let page = next.pending.first(where: { $0.value.relay != Fix.relayA }) { next.answer(page.key) }
    let tries = next.submitted(.fetch).filter { $0.0 == Fix.relayA }
    #expect(tries.count == 1 && tries.first?.1.filters.first?.authors == [author])
    next.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    next.send(.timer(.replan))
    #expect(next.machine.gone.isEmpty && next.machine.plan.relaysByAuthor[author] == [Fix.relayA])
    #expect(Self.kept(next)?.failures.isEmpty == true)
  }

  /// A read relay of the account's own that nobody followed names is tried with a question for the account's own posts:
  /// one that names nobody would bring anybody's.
  @Test func anOwnRelayThatNobodyNamesIsNotAskedForEverybody() {
    var driver = SyncDriver()
    var setup = Fix.setup([0: [Fix.relayB]])
    setup.ownReadRelays = [Fix.relayB, Fix.relayC]
    let failure = GoneRelays.Failure(since: driver.unix - 80 * Self.hour, tried: driver.unix - 21 * Self.hour)
    setup.gone = GoneRelays(failures: [Fix.relayC: failure])
    driver.send(.start(setup))
    driver.send(.relayStatus(Fix.relayB, SyncDriver.status(.open)))
    Self.wait(&driver, hours: 1)
    driver.send(.timer(.steady))
    let tries = driver.submitted(.fetch).filter { $0.0 == Fix.relayC }
    #expect(Set(tries.flatMap { $0.1.filters.map(\.authors) }) == [[Fix.account]])
  }

  /// "Your relays" says on how many days a relay did not answer. The days between two failures on which the app was
  /// closed are none of them, nor is one on which nobody saw how the try ended.
  @Test func onlyDaysOnWhichARelayWasTriedInVainAreCounted() {
    var driver = Self.driver()
    let days = { (driver: SyncDriver) in driver.machine.goneRelays.failures[Fix.relayA]?.days }
    driver.send(.relayStatus(Fix.relayB, SyncDriver.status(.open)))
    driver.send(.relayStatus(Fix.relayA, Self.failing(1)))
    Self.wait(&driver, hours: 8 * 24)
    driver.send(.relayStatus(Fix.relayA, Self.failing(2)))
    #expect(driver.machine.gone == [Fix.relayA] && days(driver) == 2)
    Self.wait(&driver, hours: 3)
    driver.send(.relayStatus(Fix.relayA, Self.failing(3)))
    #expect(days(driver) == 2, "the same day")

    // Gone, it is tried once a day.
    driver.send(.timer(.replan))
    let before = driver.submitted(.fetch).count { $0.0 == Fix.relayA }
    Self.wait(&driver, hours: 21)
    driver.send(.timer(.steady))
    #expect(driver.submitted(.fetch).count { $0.0 == Fix.relayA } > before)
    #expect(days(driver) == 2, "it may still open")
    for day in 3...7 {
      driver.send(.relayStatus(Fix.relayA, Self.failing(day + 1)))
      #expect(days(driver) == day)
      Self.wait(&driver, hours: 21)
    }
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    #expect(days(driver) == nil)
  }

  /// Nothing opened: that was our network, and no relay is to blame. Nor is one that opened and closed.
  @Test func aDayOnWhichNothingOpenedCountsAgainstNobody() {
    var driver = Self.driver()
    for failures in 1...3 {
      driver.send(.relayStatus(Fix.relayA, Self.failing(failures)))
      driver.send(.relayStatus(Fix.relayB, Self.failing(failures)))
      Self.wait(&driver, hours: 20)
    }
    #expect(driver.machine.gone.isEmpty && Self.kept(driver) == nil)
    driver.send(.relayStatus(Fix.relayB, SyncDriver.status(.open)))
    driver.send(.relayStatus(Fix.relayB, Self.failing(1)))
    #expect(driver.machine.goneRelays.failures.keys.sorted() == [Fix.relayA], "failed while B opened")
  }

  @Test func whatNobodyNamesIsForgotten() {
    let failure = GoneRelays.Failure(since: 0, tried: GoneRelays.day)
    let driver = Self.driver(gone: GoneRelays(failures: [Fix.relayA: failure, Fix.relayC: failure]))
    #expect(driver.machine.gone == [Fix.relayA])
    #expect(Set(driver.machine.plan.relays) == [Fix.relayB, Self.bootstrap])
  }

  // MARK: - Relays for one or two people

  static func small(_ index: Int) -> RelayURL { RelayURL("wss://" + "sync-small-\(index).example") }

  /// Six people on relay A; each of them has one of 24 small relays beside it.
  static func manyRelays() -> SyncSetup {
    let people = (0..<24).map { TestSigner(label: "late-author-\($0)").publicKey }
    let routes = people.enumerated().map { index, key in
      (key, AuthorRoute(author: key, relays: [Fix.relayA, small(index)], source: .relayList))
    }
    return SyncSetup(
      account: Fix.account, follows: people, routes: Dictionary(uniqueKeysWithValues: routes),
      coverage: CoverageSnapshot(kinds: SyncConfig().kinds))
  }

  /// A short look at the app opens the big relays; the small ones come when the network held for ten seconds, and what
  /// they lack is no gap row before that.
  @Test func relaysForFewPeopleWaitUntilTheNetworkHeld() {
    var driver = SyncDriver()
    let asked = { (driver: SyncDriver) in Set(driver.submitted(.fetch).map(\.0)) }
    driver.send(.start(Self.manyRelays()))
    #expect(driver.machine.plan.relays.count == 25 && asked(driver) == [Fix.relayA])
    #expect(!driver.machine.isResuming, "a pull does not wait for them")
    Self.pass(.seconds(9), &driver)
    driver.send(.networkPath(available: false))
    driver.send(.networkPath(available: true))
    Self.pass(.seconds(9), &driver)
    driver.send(.timer(.steady))
    #expect(asked(driver) == [Fix.relayA], "a timer of before")
    Self.pass(.seconds(1), &driver)
    driver.send(.timer(.steady))
    #expect(asked(driver).count == 25)
  }
}
