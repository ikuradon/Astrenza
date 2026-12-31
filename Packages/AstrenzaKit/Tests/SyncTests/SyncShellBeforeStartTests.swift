import AstrenzaCore
import FakeRelay
import Foundation
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import Store
import StoreCore
import SyncCore
import Testing

@testable import Sync

/// The sync machine exists from the shell's creation and takes the sessions' statuses before the home sync starts: what
/// it learns then must not change the home plan, the sessions' roles or what the app shows of the plan.
@Suite(.serialized, .hangCap)
struct SyncShellBeforeStartTests {
  typealias Fix = SyncFixtures

  /// Sorts before the bootstrap relays: with no relay open, a plan's tie goes to it.
  static let alpha = RelayURL("wss://alpha.example.com")

  /// One follow who writes to relay alpha and to bootstrap relay B, with an outbox budget of two relays.
  static func bootstrapWriter() throws -> SyncTestBed {
    var settings = Fix.settings
    settings.limitsRelays = true
    settings.outboxBudget = 2
    settings.mobileDataBudget = 2
    let author = Fix.authors[0]
    let discovery = Fix.accountEvents(follows: [author]) + [Fix.relayList(author, write: [alpha, Fix.bootB])]
    let relays = [Fix.relay(Fix.bootA, discovery), Fix.relay(Fix.bootB), Fix.relay(Fix.own), Fix.relay(alpha)]
    return try SyncTestBed(account: Fix.account.publicKey, settings: settings, relays: relays)
  }

  /// Discovery closed its bootstrap sessions before the home sync starts: their last status (open) does not make
  /// bootstrap relay B a relay open now, so the first plan's tie between it and relay alpha goes by order, to alpha.
  @Test func theFirstPlanIgnoresTheStatusesOfClosedSessions() async throws {
    let bed = try Self.bootstrapWriter()
    await bed.sync.discover()
    await bed.settle()
    #expect(await bed.sync.sessions.isEmpty, "discovery left a session open")
    await bed.sync.startHome()
    await bed.settle()
    let plan = try #require(await bed.sync.machine?.plan.relays)
    #expect(plan.sorted() == [Fix.own, Self.alpha].sorted())
  }

  /// Queries opened relay A (author 0's) and the account's own read relay (author 1's, by its stored kind 10002) with
  /// the discovery role before the home sync started, and still run at the start: once they end, the plan's roles
  /// hold, the own read relay's session kept open as `.own` and relay A's as `.outbox`.
  @Test func sessionsQueriesOpenedBeforeTheStartTakeTheirHomeRoles() async throws {
    let silent: (inout FakeRelayConfig) -> Void = { $0.neverAnswer = true }
    let bed = try await QueryWorld.discovered(configure: [Fix.relayA: silent, Fix.own: silent])
    try await QueryWorld.storeList(Fix.relayList(Fix.authors[1], write: [Fix.own]), in: bed)
    let first = await QueryWorld.read(QueryWorld.spec(), in: bed)
    let second = await QueryWorld.read(QueryWorld.spec(Fix.authors[1]), in: bed)
    await bed.settle()
    #expect(await bed.sync.sessions[Fix.relayA] == .discovery)
    #expect(await bed.sync.sessions[Fix.own] == .discovery)
    await bed.sync.startHome()
    await bed.settle()
    #expect(await bed.sync.sessions[Fix.relayA] == .discovery, "a re-role ended a running query")
    await bed.advance(by: .seconds(SyncConfig().queryTimeLimit.milliseconds / 1000))
    _ = await spin(until: { first.end != nil && second.end != nil }, "the queries did not end")
    #expect(await bed.sync.sessions[Fix.own] == .own)
    #expect(await bed.sync.sessions[Fix.relayA] == .outbox)
  }
}
