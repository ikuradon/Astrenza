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
@Suite(.serialized, .timeLimit(.minutes(2)))
struct SyncShellDegradedTests {
  typealias Fix = SyncFixtures

  /// One follow writing to relays A and B, read from one relay (redundancy 1) besides the account's own relay.
  static func bed() throws -> SyncTestBed {
    var settings = Fix.settings
    settings.redundancy = 1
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
}

/// Mobile data mode through the shell (R7): the pool's relay budget and the plan follow it.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct SyncShellMobileDataTests {
  typealias Fix = SyncFixtures

  @Test func mobileDataModeLowersTheBudgetOfThePoolAndThePlan() async throws {
    var settings = Fix.settings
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
}
