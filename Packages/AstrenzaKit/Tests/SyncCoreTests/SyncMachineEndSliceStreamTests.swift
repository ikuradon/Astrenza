import AstrenzaCore
import NostrKit
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// A slice of the end on relays with one subscription slot (decision 0002, "End slices"): it takes the live stream's
/// slot, and the page for the seconds the stream was away is the sync's own work, not a load the user asked for.
struct SyncMachineEndSliceStreamTests {
  typealias Fix = SyncFixtures

  static let oneSlot = RelayInformation(maxSubscriptions: 1)

  /// Answers every request waiting on `relay`, those the answers start included.
  static func answerAll(_ world: inout EndWorld, on relay: RelayURL) {
    while let id = world.driver.pending.filter({ $0.value.relay == relay }).keys.min(by: {
      $0.description < $1.description
    }) {
      world.driver.answer(id)
    }
  }

  /// Authors 0 on relay A and 1 on relay B, both with one slot. Relay A answered its part of the slice after five
  /// seconds, so its stream went out again and gave the slot to the page for those seconds.
  static func followUpWhileRelayBPages() throws -> EndWorld {
    var world = EndWorld([0: [Fix.relayA], 1: [Fix.relayB]], information: oneSlot)
    world.driver.autoAnswer = false
    world.driver.send(.loadOlder(try world.loader.askNext(lowest: world.lowest)))
    world.advance(5)
    while !world.driver.machine.resumePaging(Fix.relayA) {
      let id = try #require(
        world.driver.pending.filter { $0.value.relay == Fix.relayA }.keys.min { $0.description < $1.description },
        "no page for the stream's seconds went out")
      world.driver.answer(id)
    }
    return world
  }

  @Test func aStreamsOwnPageOnARelayTheSliceLeftDoesNotStopTheSlice() throws {
    var world = try Self.followUpWhileRelayBPages()
    #expect(world.take(1) == nil, "relay B still pages")
    Self.answerAll(&world, on: Fix.relayB)
    let ended = world.take(1)
    let result = try #require(ended)
    #expect(result.outcome == .answered(holes: false, cut: false))
    #expect(world.loader.askedDownTo == EndWorld.lowest - 3600)
  }

  /// A pull joins that page on relay A and pages relay B itself: there the slice gives way, as to any pull.
  @Test func aPullStillStopsTheSliceWhereItPages() throws {
    var world = try Self.followUpWhileRelayBPages()
    world.driver.send(.resume)
    let ended = world.take(1)
    let result = try #require(ended)
    #expect(result.outcome == .waiting(.busy))
    #expect(world.loader.askedDownTo == nil)
  }

  /// More slices than the follow-up budget, each keeping the stream away for five seconds: every one of those stretches
  /// is paged when the stream goes out again, so scrolling down leaves no gap row at the list's top.
  @Test func manySlicesOnAOneSlotRelayLeaveNoGap() throws {
    var world = EndWorld([0: [Fix.relayA]], information: Self.oneSlot)
    world.driver.autoAnswer = false
    for round in 1...(world.driver.machine.config.liveFollowUps + 3) {
      world.advance(5)
      world.driver.send(.loadOlder(try world.loader.askNext(lowest: world.lowest)))
      world.advance(5)
      Self.answerAll(&world, on: Fix.relayA)
      let ended = world.take(round)
      #expect(ended?.outcome == .answered(holes: false, cut: false), "slice \(round)")
      #expect(world.driver.machine.relays[Fix.relayA]?.live != nil, "slice \(round): the stream did not go out again")
      #expect(world.rows.isEmpty, "slice \(round) left \(world.rows)")
    }
  }
}
