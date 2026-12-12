import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// A newer discovery result while the home sync runs (decision 0002, "Launch from the stored discovery snapshot"): one
/// replan moves the sync to the new follows and routes. A relay the plan drops stops, a relay it adds resumes from the
/// stored coverage it was given, and a relay whose authors stay keeps its stream.
struct SyncMachineRoutesChangedTests {
  typealias Fix = SyncFixtures

  static func coverage(_ author: Int, on relay: RelayURL, _ range: ClosedRange<Int64>) -> CoverageSnapshot {
    var snapshot = CoverageSnapshot(kinds: SyncConfig().kinds)
    snapshot.record(
      CoverageInterval(
        relay: relay, shape: Filter(authors: [Fix.authors[author].publicKey], kinds: SyncConfig().kinds).shape,
        since: range.lowerBound, until: range.upperBound))
    return snapshot
  }

  static func routes(_ table: [Int: [RelayURL]], coverage: CoverageSnapshot) -> SyncRoutes {
    SyncRoutes(
      follows: table.keys.sorted().map { Fix.authors[$0].publicKey }, routes: Fix.routes(table), ownReadRelays: [],
      coverage: coverage)
  }

  /// Author 1 is no longer followed and author 2 is new: relay B leaves the plan, relay C joins it, and relay A, whose
  /// authors stay, keeps its live stream.
  @Test func aChangeOfFollowsMovesThePlanAndKeepsTheRelaysThatStay() throws {
    var driver = SyncDriver()
    driver.send(.start(Fix.setup([0: [Fix.relayA], 1: [Fix.relayB]])))
    for relay in [Fix.relayA, Fix.relayB] { driver.send(.relayStatus(relay, SyncDriver.status(.open))) }
    let streamA = try #require(driver.machine.relays[Fix.relayA]?.live)
    let streamB = try #require(driver.machine.relays[Fix.relayB]?.live)
    let before = driver.commands.count
    let covered = Fix.now - 600...Fix.now - 300
    let new = Self.routes([0: [Fix.relayA], 2: [Fix.relayC]], coverage: Self.coverage(2, on: Fix.relayC, covered))
    driver.send(.routesChanged(new))
    let commands = Array(driver.commands[before...])
    #expect(Set(driver.machine.plan.relays) == [Fix.relayA, Fix.relayC])
    #expect(driver.machine.follows == [0, 2].map { Fix.authors[$0].publicKey })
    #expect(commands.contains(.cancel(Fix.relayB, streamB)), "relay B's stream was not cancelled")
    #expect(!commands.contains(.cancel(Fix.relayA, streamA)), "relay A restarted although its authors stayed")
    #expect(driver.machine.relays[Fix.relayB] == nil)
    // The stored coverage joined the machine's (the resume then completed up to now on top of it).
    #expect(
      driver.machine.coverage.covered(Fix.authors[2].publicKey, on: Fix.relayC).first?.lowerBound == covered.lowerBound)
    // Relay C resumes from the stored coverage it was given, not from the window's start.
    let fetches = commands.compactMap { command -> Filter? in
      guard case .submit(Fix.relayC, let spec) = command, spec.mode == .fetch else { return nil }
      return spec.filters.first
    }
    #expect(!fetches.isEmpty, "relay C did not resume")
    #expect(fetches.allSatisfy { ($0.since ?? 0) > covered.upperBound - 60 }, "\(fetches.map(\.since))")
  }

  /// Only an author's route changed (same follows): the relay it moved to resumes, and the follows stay.
  @Test func aChangedRouteAloneReplans() {
    var driver = SyncDriver()
    driver.send(.start(Fix.setup([0: [Fix.relayA], 1: [Fix.relayB]])))
    driver.send(
      .routesChanged(
        Self.routes([0: [Fix.relayA], 1: [Fix.relayC]], coverage: CoverageSnapshot(kinds: SyncConfig().kinds))))
    #expect(Set(driver.machine.plan.relays) == [Fix.relayA, Fix.relayC])
    #expect(driver.machine.follows == [0, 1].map { Fix.authors[$0].publicKey })
  }

  /// Before the start nothing runs, so nothing moves: the shell starts the sync from the newer result instead.
  @Test func aChangeBeforeTheStartDoesNothing() {
    var driver = SyncDriver()
    let commands = driver.send(
      .routesChanged(Self.routes([0: [Fix.relayA]], coverage: CoverageSnapshot(kinds: SyncConfig().kinds))))
    #expect(commands.isEmpty)
    #expect(driver.machine.follows.isEmpty)
  }

  /// A later discovery numbers its requests after an earlier one's, so a late answer to the earlier one is never taken
  /// for its own.
  @Test func aLaterDiscoveryNumbersItsRequestsAfterTheEarlierOnes() {
    let account = Fix.authors[5].publicKey
    let relay = RelayURL("wss://boot.example.com")
    var first = DiscoveryMachine(account: account, bootstrap: [relay])
    let firstIDs = first.handle(.start, now: .zero).compactMap { command -> RequestID? in
      if case .submit(_, let spec) = command { spec.id } else { nil }
    }
    var second = DiscoveryMachine(account: account, bootstrap: [relay], requestBase: first.requestNumber)
    let secondIDs = second.handle(.start, now: .zero).compactMap { command -> RequestID? in
      if case .submit(_, let spec) = command { spec.id } else { nil }
    }
    #expect(!firstIDs.isEmpty && !secondIDs.isEmpty)
    #expect(Set(firstIDs).isDisjoint(with: secondIDs), "\(firstIDs) \(secondIDs)")
    // An answer to the earlier discovery's request changes nothing in the later one.
    #expect(second.handle(.finished(firstIDs[0]), now: .zero).isEmpty)
    #expect(second.phase == .account)
  }
}
