import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import Testing

@testable import SyncCore

/// A background discovery shares the home sync's sessions (decision 0002, "Launch from the stored discovery
/// snapshot"): a discovery fetch that waits for a slot makes the live stream yield the slots it holds, as a page does,
/// and a session replaced for its role has its stream sent again and its pages ended.
struct SyncMachineSharedSessionTests {
  typealias Fix = SyncFixtures
  static let oneSlot = RelayInformation(maxSubscriptions: 1)

  /// A one-slot relay whose resume ended: its live stream holds the slot.
  static func streaming() throws -> (SyncDriver, RequestID) {
    var driver = SyncDriver()
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open, information: oneSlot)))
    let live = try #require(driver.machine.relays[Fix.relayA]?.live)
    #expect(driver.machine.ranges.isEmpty, "the resume still pages")
    return (driver, live)
  }

  /// A discovery fetch waits on the one slot: the stream yields it, and goes out again once the fetch no longer waits.
  @Test func aWaitingDiscoveryFetchTakesTheStreamsOnlySlot() throws {
    var (driver, live) = try Self.streaming()
    let before = driver.commands.count
    driver.send(.slotWanted(Fix.relayA, true))
    #expect(driver.commands[before...].contains(.cancel(Fix.relayA, live)), "the stream kept the only slot")
    #expect(driver.machine.relays[Fix.relayA]?.live == nil)
    driver.send(.slotWanted(Fix.relayA, false))
    let again = try #require(driver.machine.relays[Fix.relayA]?.live, "the stream did not go out again")
    #expect(again != live)
  }

  /// While the fetch waits, a stream asked for again (a reconnect) waits too.
  @Test func aStreamAskedForWhileTheFetchWaitsWaits() throws {
    var (driver, _) = try Self.streaming()
    driver.send(.slotWanted(Fix.relayA, true))
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.connecting, information: Self.oneSlot)))
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open, information: Self.oneSlot)))
    #expect(driver.machine.relays[Fix.relayA]?.live == nil, "the stream took the slot the fetch waits for")
  }

  /// A relay with slots to spare keeps its stream: the fetch fits beside it.
  @Test func aRelayWithSlotsToSpareKeepsItsStream() throws {
    var driver = SyncDriver()
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    let live = try #require(driver.machine.relays[Fix.relayA]?.live)
    let before = driver.commands.count
    driver.send(.slotWanted(Fix.relayA, true))
    #expect(!driver.commands[before...].contains(.cancel(Fix.relayA, live)))
    #expect(driver.machine.relays[Fix.relayA]?.live == live)
  }

  /// The relay's session was replaced: the stream goes out again under a new id, and a page that ran ends as
  /// interrupted (its range does not wait for an answer that never comes).
  @Test func aReplacedSessionSendsTheStreamAgainAndEndsItsPages() throws {
    var driver = SyncDriver()
    driver.autoAnswer = false
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    let live = try #require(driver.machine.relays[Fix.relayA]?.live)
    let pages = Set(driver.machine.owners.keys.filter { $0 != live })
    #expect(!pages.isEmpty, "no page ran")
    driver.send(.sessionReplaced(Fix.relayA))
    let again = try #require(driver.machine.relays[Fix.relayA]?.live, "the stream did not go out again")
    #expect(again != live)
    #expect(pages.allSatisfy { driver.machine.owners[$0] == nil }, "a page of the old session still waits")
  }
}
