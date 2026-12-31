import AstrenzaCore
import NostrKit
import RelayCore
import RelayPoolTestSupport
import StoreCore
import Testing

@testable import RelayPool

/// Connections, lifecycle, path, ping and learned limits through the shell.
@Suite(.hangCap)
struct PoolLifecycleTests {
  typealias Fixtures = PoolFixtures

  @Test func backgroundClosesEverythingAndForegroundReconnects() async {
    let bed = PoolTestBed()
    _ = await bed.open(Fixtures.relayA)
    await bed.pool.setForeground(false)
    await bed.pool.drain()
    #expect(bed.closes == [1000])
    await bed.advance(by: .minutes(5))
    #expect(bed.opens == 1, "no reconnect in the background")
    await bed.pool.setForeground(true)
    await bed.pool.drain()
    #expect(bed.opens == 2)
  }

  @Test func aSessionOpenedInTheBackgroundWaitsForTheForeground() async {
    let bed = PoolTestBed()
    await bed.pool.setForeground(false)
    _ = await bed.open(Fixtures.relayA, opened: false)
    #expect(bed.opens == 0)
    await bed.pool.setForeground(true)
    await bed.pool.drain()
    #expect(bed.opens == 1)
  }

  @Test func aLazyRelayOpensOnDemandAndClosesAfterTheIdleGrace() async {
    let bed = PoolTestBed()
    let key = await bed.open(Fixtures.relayA, role: .discovery)
    #expect(bed.opens == 0)
    await bed.pool.submit(Fixtures.fetch("profile", Filter(kinds: [0], limit: 1)), to: key)
    await bed.pool.drain()
    #expect(bed.opens == 1)
    await bed.relay(.opened)
    await bed.relay(Fixtures.frame(.eose(subscriptionID: "rc-f1", hints: nil)))
    #expect(bed.sentTypes == ["REQ", "CLOSE"])
    await bed.advance(by: .seconds(29))
    #expect(bed.closes.isEmpty)
    await bed.advance(by: .seconds(2))
    #expect(bed.closes == [1000])
  }

  @Test func closeCode4000NeverReconnects() async {
    let bed = PoolTestBed()
    let key = await bed.open(Fixtures.relayA)
    await bed.pool.submit(Fixtures.stream("home"), to: key)
    await bed.pool.drain()
    await bed.relay(.closed(code: 4000))
    #expect(await bed.finished("home") == RequestOutcome(ends: [.interrupted]))
    #expect(await bed.events.contains(.health(key, .closedForGood)))
    await bed.advance(by: .hours(2))
    await bed.pool.setForeground(false)
    await bed.pool.setForeground(true)
    await bed.pool.drain()
    #expect(bed.opens == 1)
  }

  @Test func pingEveryTwoMinutesAndADeadSocketIsReplaced() async {
    let bed = PoolTestBed()
    _ = await bed.open(Fixtures.relayA)
    await bed.advance(to: .seconds(120))
    #expect(bed.pings == 1)
    await bed.relay(.pong)
    await bed.advance(to: .seconds(239))
    #expect(bed.closes.isEmpty)
    await bed.advance(to: .seconds(240))
    #expect(bed.pings == 2)
    // No pong: the ping timeout (15 s) closes the socket and the backoff reconnects.
    await bed.advance(to: .seconds(255))
    #expect(bed.closes == [1000])
    await bed.advance(to: .seconds(260))
    #expect(bed.opens == 2)
  }

  /// From one Wi-Fi to another nothing the path says is different, and the sockets are dead all the same.
  @Test func aPathUpdateAsksTheOpenSocketForASignOfLife() async {
    let bed = PoolTestBed()
    _ = await bed.open(Fixtures.relayA)
    let wifi = NetworkPathStatus(available: true, interfaces: ["wifi"])
    await bed.pool.setNetworkPath(wifi)
    #expect(bed.pings == 0, "the first word on the path is no change")
    await bed.pool.setNetworkPath(wifi)
    await bed.pool.drain()
    #expect(bed.pings == 1 && bed.sent.isEmpty, "a ping, no question to the relay's database")
    await bed.relay(.pong)
    await bed.advance(by: .seconds(30))
    #expect(bed.closes.isEmpty)
    await bed.pool.setNetworkPath(wifi)
    await bed.advance(by: .seconds(9))
    #expect(bed.closes.isEmpty)
    await bed.advance(by: .seconds(1))
    #expect(bed.closes == [1000])
  }

  /// A phone between two networks says up to ten things in a second.
  @Test func whatThePathSaysWithinThreeSecondsOfItsReturnIsOneChange() async {
    let bed = PoolTestBed()
    _ = await bed.open(Fixtures.relayA, opened: false)
    let wifi = NetworkPathStatus(available: true, interfaces: ["wifi"])
    let mobile = NetworkPathStatus(available: true, interfaces: ["cellular"])
    await bed.pool.setNetworkPath(wifi)
    await bed.pool.setNetworkPath(NetworkPathStatus(available: false))
    await bed.pool.setNetworkPath(mobile)
    #expect(bed.opens == 2, "it connects at once")
    for status in [wifi, mobile, NetworkPathStatus(available: false), wifi, mobile] {
      await bed.pool.setNetworkPath(status)
    }
    await bed.advance(by: .seconds(2))
    #expect(bed.opens == 2)
    await bed.advance(by: .seconds(1))
    #expect(bed.opens == 3, "and once more on the path that stayed")
    await bed.advance(by: .seconds(4))
    #expect(bed.opens == 3)
  }

  @Test func mostRelaysFailingIsAnOutageAndThePathReturnResetsTheirBackoff() async {
    let bed = PoolTestBed()
    var keys: [SessionKey] = []
    for relay in [Fixtures.relayA, Fixtures.relayB, Fixtures.relayC] { keys.append(await bed.open(relay)) }
    for connection in bed.transport.connections { await connection.deliver(.closed(code: 1006)) }
    await bed.pool.drain()
    await bed.advance(by: .seconds(5))
    #expect(await bed.events.contains(.outage(true)))
    await bed.pool.setNetworkPath(NetworkPathStatus(available: false))
    await bed.pool.setNetworkPath(NetworkPathStatus(available: true, interfaces: ["wifi"]))
    await bed.pool.drain()
    #expect(await bed.events.contains(.outage(false)))
    for key in keys {
      #expect(await bed.pool.slots[key]?.session.connection.failures == 0, "\(key)")
    }
  }

  /// Decision 0002, M2b-3 shell line: learned limits are persisted with wall-clock times and converted to the monotonic
  /// clock on restore, so they expire one lifetime after they were learned, across launches.
  @Test func learnedLimitsSurviveARelaunchWithWallClockTimes() async throws {
    let bed = PoolTestBed()
    let key = await bed.open(Fixtures.relayA)
    await bed.advance(to: .seconds(5))
    for (index, kind) in [1, 7, 9735].enumerated() {
      await bed.pool.submit(Fixtures.stream("s\(index)", Filter(kinds: [kind])), to: key)
    }
    await bed.pool.drain()
    await bed.relay(
      Fixtures.frame(.closed(subscriptionID: "rc-s3", reason: RelayReason("error: too many subscriptions"))))
    let saved = try #require(await bed.learned.saved[Fixtures.relayA])
    #expect(saved.concurrencyCap == 2)
    #expect(saved.learnedAtUnixMilliseconds[.concurrencyCap] == 1_700_000_005_000)

    // Six days later, a new launch: a new monotonic origin.
    let sixDays = Interval.hours(24 * 6)
    let relaunched = PoolTestBed(
      learned: MemoryLearnedLimits([Fixtures.relayA: saved]),
      unixMillisecondsAtZero: 1_700_000_000_000 + sixDays.milliseconds)
    let restoredKey = await relaunched.open(Fixtures.relayA, opened: false)
    let learned = try #require(await relaunched.pool.slots[restoredKey]?.session.requests.learned)
    #expect(learned.concurrencyCap == 2)
    #expect(learned.learnedAt[.concurrencyCap] == Instant(milliseconds: 5_000 - sixDays.milliseconds))
    // Just before one lifetime from when it was learned (a day and 5 s from here) the entry holds; then it expires
    // and the advertised value is back.
    await relaunched.advance(by: .hours(24) + .seconds(4))
    await relaunched.pool.submit(Fixtures.fetch("sooner"), to: restoredKey)
    await relaunched.pool.drain()
    #expect(await relaunched.pool.slots[restoredKey]?.session.requests.limits.maxSubscriptions == 2)
    await relaunched.advance(by: .seconds(1))
    await relaunched.pool.submit(Fixtures.fetch("later"), to: restoredKey)
    await relaunched.pool.drain()
    #expect(await relaunched.pool.slots[restoredKey]?.session.requests.limits.maxSubscriptions == 10)
    #expect(await relaunched.learned.saved[Fixtures.relayA]?.concurrencyCap == nil)
  }

  /// The M2b-3 review's m1: a close while the open waits for its learned limits cancels the open.
  @Test func aCloseWhileTheOpenLoadsCancelsIt() async {
    let gate = GatedLearnedLimits()
    let bed = PoolTestBed(persistence: gate)
    let key = SessionKey(relay: Fixtures.relayA, account: Fixtures.account.publicKey)
    let opening = Task { await bed.pool.openSession(relay: Fixtures.relayA, account: key.account, role: .own) }
    await gate.waitForLoad()
    await bed.pool.closeSession(key)
    gate.releaseAll()
    #expect(await opening.value == key)
    await bed.pool.drain()
    #expect(await bed.pool.sessionKeys.isEmpty)
    #expect(bed.transport.connections.isEmpty)
    #expect(bed.fetcher.fetches.isEmpty)
  }

  /// The M2b-3 re-review's F1: two opens of one key while the limits load both end with the session open, whichever
  /// load returns first; the second reuses the first's session.
  @Test func twoOpensWhileTheLimitsLoadBothEndWithTheSession() async {
    let gate = GatedLearnedLimits()
    let bed = PoolTestBed(persistence: gate)
    let key = SessionKey(relay: Fixtures.relayA, account: Fixtures.account.publicKey)
    let first = Task { await bed.pool.openSession(relay: Fixtures.relayA, account: key.account, role: .own) }
    await gate.waitForLoad()
    let second = Task { await bed.pool.openSession(relay: Fixtures.relayA, account: key.account, role: .own) }
    await gate.waitForLoad(count: 2)
    gate.releaseFirst()
    #expect(await first.value == key)
    #expect(await bed.pool.submit(Fixtures.fetch("first"), to: key))
    gate.releaseFirst()
    #expect(await second.value == key)
    #expect(await bed.pool.submit(Fixtures.fetch("second"), to: key))
    await bed.pool.drain()
    #expect(await bed.pool.sessionKeys == [key])
    #expect(bed.transport.connections.count == 1)
    #expect(bed.fetcher.fetches == [Fixtures.relayA])
  }

  /// Open, close, open while the limits load: the close cancels only the open that started before it; the later open
  /// opens the session.
  @Test func aCloseCancelsOnlyTheOpensStartedBeforeIt() async {
    let gate = GatedLearnedLimits()
    let bed = PoolTestBed(persistence: gate)
    let key = SessionKey(relay: Fixtures.relayA, account: Fixtures.account.publicKey)
    let cancelled = Task { await bed.pool.openSession(relay: Fixtures.relayA, account: key.account, role: .own) }
    await gate.waitForLoad()
    await bed.pool.closeSession(key)
    let reopened = Task { await bed.pool.openSession(relay: Fixtures.relayA, account: key.account, role: .own) }
    await gate.waitForLoad(count: 2)
    gate.releaseFirst()
    #expect(await cancelled.value == key)
    #expect(await bed.pool.sessionKeys.isEmpty)
    #expect(await !bed.pool.submit(Fixtures.fetch("too early"), to: key))
    gate.releaseFirst()
    #expect(await reopened.value == key)
    #expect(await bed.pool.submit(Fixtures.fetch("reopened"), to: key))
    await bed.pool.drain()
    #expect(await bed.pool.sessionKeys == [key])
    #expect(bed.transport.connections.count == 1)
  }
}
