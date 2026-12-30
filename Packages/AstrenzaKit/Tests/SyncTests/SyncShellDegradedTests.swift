import AstrenzaCore
import FakeRelay
import Foundation
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPoolTestSupport
import StoreCore
import Synchronization
import Testing

@testable import RelayPool
@testable import Store
@testable import Sync
@testable import SyncCore

/// Relays that keep failing to connect, through the shell (decision 0002, degraded relays): the pool's failure count
/// reaches the machine, its replan and cooldown timers run, and relay diagnostics shows the degraded relay.
@Suite(.serialized, .hangCap)
struct SyncShellDegradedTests {
  typealias Fix = SyncFixtures

  /// One follow writing to relays A and B, read from one relay (redundancy 1) besides the account's own relay.
  static func bed() throws -> SyncTestBed {
    var settings = Fix.settings
    settings.redundancy = 1
    settings.limitsRelays = true
    settings.outboxBudget = 3
    settings.mobileDataBudget = 3
    let author = Fix.authors[0]
    let discovery = Fix.accountEvents(follows: [author]) + [Fix.relayList(author, write: [Fix.relayA, Fix.relayB])]
    let relays = [
      Fix.relay(Fix.bootA, discovery), Fix.relay(Fix.bootB), Fix.relay(Fix.own), Fix.relay(Fix.relayA),
      Fix.relay(Fix.relayB),
    ]
    return try SyncTestBed(account: Fix.account.publicKey, settings: settings, relays: relays)
  }

  @Test func aRelayThatKeepsFailingIsDegradedAndItsAuthorMovesInOneReplan() async throws {
    let bed = try Self.bed()
    bed.network.setReachable(Fix.relayA, false)
    await bed.discoverAndStart()
    var machine = try #require(await bed.sync.machine)
    #expect(machine.plan.relays.contains(Fix.relayA), "planned before it failed")
    // The pool's backoff retries A (1 s, 2 s, 4 s, ...): its fourth failure degrades it, and the next tick replans.
    await bed.advance(by: .seconds(20))
    machine = try #require(await bed.sync.machine)
    let until = try #require(machine.degraded[Fix.relayA])
    #expect(machine.statuses[Fix.relayA].map { $0.failures >= 4 } ?? true)
    #expect(Set(machine.plan.relays) == [Fix.own, Fix.relayB], "\(machine.plan.relays)")
    var state = await bed.state
    let diagnostics = try #require(state.relays[Fix.relayA])
    let expectedEnd = bed.unixNow + (until - bed.clock.now).milliseconds / 1000
    #expect(diagnostics.degradedUntil == expectedEnd)
    #expect(state.plan?.relays.contains(Fix.relayA) == false)
    #expect(await bed.sync.pool.hasSession(SessionKey(relay: Fix.relayA, account: Fix.account.publicKey)) == false)
    // The cooldown ends: A is a candidate again (B, open, keeps the author on a tie) and no longer shown as degraded.
    bed.network.setReachable(Fix.relayA, true)
    await bed.advance(by: .minutes(5))
    machine = try #require(await bed.sync.machine)
    #expect(machine.degraded.isEmpty)
    state = await bed.state
    #expect(state.relays[Fix.relayA]?.degradedUntil == nil)
  }

  /// A relay that wants fewer connections: its author is read from the other one at once, and the diagnostics say until
  /// when.
  @Test func aRelayThatRefusesIsReadElsewhereUntilItsWaitIsOver() async throws {
    let bed = try Self.bed()
    bed.network.setRefusal(Fix.relayA, ConnectionEnd(status: 429, retryAfter: .minutes(2)))
    await bed.discoverAndStart()
    await bed.advance(by: .seconds(3))
    var state = await bed.state
    #expect(state.plan?.relays.sorted() == [Fix.own, Fix.relayB].sorted())
    let until = try #require(state.relays[Fix.relayA]?.refusedUntil)
    #expect((bed.unixNow + 110...bed.unixNow + 120).contains(until))
    await SyncShellOutboxTests.offline(bed)
    await SyncShellOutboxTests.online(bed)
    await bed.advance(by: .seconds(100))
    #expect(bed.opens(Fix.relayA) == 1, "a path that returns does not skip it")
    bed.network.setRefusal(Fix.relayA, nil)
    bed.network.setReachable(Fix.relayB, false)
    await bed.drop(Fix.relayB)
    await bed.advance(by: .seconds(20))
    state = await bed.state
    #expect(state.relays[Fix.relayA]?.refusedUntil == nil)
    #expect(state.plan?.relays.contains(Fix.relayA) == true)
    #expect(state.relays[Fix.relayA]?.link == .open)
  }

  /// What the account writes for such a relay waits as long, and costs no attempt.
  @Test func aPostWaitsForARelayThatRefuses() async throws {
    let bed = try SyncShellOutboxTests.world()
    bed.network.setRefusal(Fix.relayA, ConnectionEnd(status: 429, retryAfter: .minutes(2)))
    let post = SyncShellOutboxTests.post()
    try await bed.sync.publish(post)
    await bed.settle()
    #expect(SyncShellOutboxTests.holds(Fix.own, post, in: bed))
    await bed.advance(by: .seconds(110))
    #expect(bed.opens(Fix.relayA) == 1)
    let sent = await SyncShellOutboxTests.item(post, in: bed)?.relays.first { $0.relay == Fix.relayA }
    #expect(sent?.attempts == 0 && sent?.progress == .waiting)
    #expect(sent?.reason.map(UnsentReason.init) == .limited)
    bed.network.setRefusal(Fix.relayA, nil)
    await bed.advance(by: .seconds(15))
    #expect(SyncShellOutboxTests.holds(Fix.relayA, post, in: bed))
    #expect(await bed.state.outbox.isEmpty)
  }
}

extension SyncTestBed {
  /// The connections begun to a relay so far.
  func opens(_ relay: RelayURL) -> Int {
    transport.actions.count { if case .open(_, let url) = $0 { RelayURL(url) == relay } else { false } }
  }
}

/// Relays A, B and the own relay fail one after another, 20 s apart: A and B are degraded on the way, and their
/// sessions closed, but each keeps its status, so once the own relay fails too the failures read as the app's own
/// network and every degradation is lifted (decision 0002, outage guard).
@Suite(.serialized, .hangCap)
struct SyncShellOutageGuardTests {
  typealias Fix = SyncFixtures

  @Test func relaysThatFailOneAfterAnotherAreLiftedOnceTheOwnRelayFails() async throws {
    let bed = try SyncShellDegradedTests.bed()
    await bed.discoverAndStart()
    #expect(try #require(await bed.sync.machine).plan.relays.sorted() == [Fix.own, Fix.relayA].sorted())
    for relay in [Fix.relayA, Fix.relayB] {
      bed.network.setReachable(relay, false)
      await bed.drop(relay)
      await bed.advance(by: .seconds(20))
      #expect(await bed.sync.machine?.degraded[relay] != nil, "\(relay) was not degraded")
      #expect(await bed.sync.sessions[relay] == nil, "the degraded relay's session stayed open")
    }
    bed.network.setReachable(Fix.own, false)
    await bed.drop(Fix.own)
    await bed.advance(by: .seconds(20))
    let machine = try #require(await bed.sync.machine)
    #expect(machine.degraded.isEmpty, "\(machine.degraded.keys.sorted())")
    #expect(machine.plan.relays.sorted() == [Fix.own, Fix.relayA].sorted())
  }
}

/// Mobile data mode through the shell (R7): the pool's relay budget and the plan follow it.
@Suite(.serialized, .hangCap)
struct SyncShellMobileDataTests {
  typealias Fix = SyncFixtures

  @Test func mobileDataModeLowersTheBudgetOfThePoolAndThePlan() async throws {
    var settings = Fix.settings
    settings.limitsRelays = true
    settings.mobileDataBudget = 2
    let bed = try SyncWorld.make(settings: settings)
    await bed.discoverAndStart()
    let normal = try #require(await bed.state.plan?.relays)
    #expect(normal.count > 2)
    await bed.sync.setMobileData(true)
    await bed.settle()
    var state = await bed.state
    #expect(state.mobileData)
    #expect(state.plan?.relays.count == 2, "\(String(describing: state.plan?.relays))")
    #expect(await bed.sync.pool.sessionLimits.relayBudget == 2)
    let sessions = await bed.sync.pool.sessionKeys.count
    #expect(sessions <= 2)
    await bed.sync.setMobileData(false)
    await bed.settle()
    state = await bed.state
    #expect(!state.mobileData)
    #expect(state.plan?.relays == normal)
    #expect(await bed.sync.pool.sessionLimits.relayBudget == settings.outboxBudget)
  }

  /// A train stops for half a minute in a station with Wi-Fi: nothing is connected and nothing left for it. What the
  /// user chose, and the first network after the start, count at once.
  @Test func howManyRelaysAreReadFollowsTheNetworkAfterAMinute() async throws {
    var settings = Fix.settings
    settings.limitsRelays = true
    settings.mobileDataBudget = 2
    let bed = try SyncWorld.make(settings: settings)
    let wifi = NetworkPathStatus(available: true, interfaces: ["wifi"])
    await bed.sync.setMobileData(true, picturesWait: true, settles: true)
    #expect(await bed.sync.pool.sessionLimits.relayBudget == 2, "the start waits for nothing")
    await bed.sync.setNetworkPath(wifi)
    await bed.sync.setMobileData(false, picturesWait: false, settles: false)
    await bed.discoverAndStart()
    let normal = try #require(await bed.state.plan?.relays)
    #expect(normal.count > 2)
    await bed.sync.setMobileData(true, picturesWait: true, settles: true)
    var state = await bed.state
    #expect(state.mobileData && state.picturesWait, "pictures wait at once")
    await bed.advance(by: .seconds(59))
    await bed.sync.setMobileData(false, picturesWait: false, settles: true)
    await bed.advance(by: .seconds(30))
    #expect(await bed.state.plan?.relays == normal)
    await bed.sync.setMobileData(true, picturesWait: true, settles: true)
    await bed.advance(by: .seconds(59))
    #expect(await bed.state.plan?.relays == normal)
    await bed.advance(by: .seconds(1))
    await bed.settle()
    state = await bed.state
    #expect(state.plan?.relays.count == 2)
    #expect(await bed.sync.pool.sessionLimits.relayBudget == 2)
  }
}
