import Foundation
import NostrKit
import RelayPool
import SyncCore
import Synchronization
import Testing

@testable import Sync

/// A slice of the end of the home timeline on the sync shell (decision 0002, "End slices"): `loadOlder` asks the relays
/// for it and returns once it ended, after what it stored, with the posts the store holds in it; the home floor is
/// published; a slice the sync's stop cuts off moves nothing.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct SyncShellEndSliceTests {
  typealias Fix = SyncFixtures

  /// Four hours back: below the window the start pages.
  static let through = Fix.now - 4 * 3600

  @Test func aSliceReturnsOnceItEndedWithThePostsTheStoreHolds() async throws {
    let older = Fix.notes(Fix.authors[0], count: 10, newest: Self.through - 100, step: 60)
    let bed = try SyncWorld.make(notes: [0: older])
    await bed.discoverAndStart()
    let floor = try #require(await bed.state.homeFloor)
    #expect(floor == Fix.now - 3600, "every follow starts at the window")
    let stream = await bed.sync.storedEvents()
    let slice = Task { await bed.sync.loadOlder(through: Self.through, span: 3600, tapped: true) }
    guard await spin(until: { await bed.sync.machine?.endSlices.count == 1 }) else { return }
    await bed.settle()
    let result = await slice.value
    #expect(result.slice == (Self.through - 3600)...Self.through)
    #expect(result.outcome == .answered(holes: false, cut: false), "\(result.outcome)")
    #expect(result.askedDownTo == Self.through - 3600)
    #expect(result.sent)
    #expect(result.posts == older.count)
    var beforeMark = 0
    for await batch in stream {
      if batch.isEmpty { break }
      beforeMark += batch.count
    }
    #expect(beforeMark == older.count, "the slice's posts came before its mark")
    #expect(await bed.state.homeFloor == floor, "a slice does not move the floor")
  }

  /// Relay A never answers: the slice runs until the sync stops, and then says only that.
  @Test func aSliceTheSyncStopsMovesNothing() async throws {
    let bed = try SyncWorld.make(configure: [Fix.relayA: { $0.neverAnswer = true }])
    await bed.discoverAndStart()
    let slice = Task { await bed.sync.loadOlder(through: Self.through, span: 3600, tapped: true) }
    guard await spin(until: { await bed.sync.machine?.isLoadingOlder == true }) else { return }
    await bed.sync.stop()
    let result = await slice.value
    #expect(result.outcome == .syncStopped)
    #expect(result.askedDownTo == nil)
  }
}
