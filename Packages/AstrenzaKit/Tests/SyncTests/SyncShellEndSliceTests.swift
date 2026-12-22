import Foundation
import GRDB
import NostrKit
import RelayPool
import StoreCore
import SyncCore
import Synchronization
import Testing

@testable import Store
@testable import Sync

/// A slice of the end of the home timeline on the sync shell (decision 0002, "End slices"): `loadOlder` asks the relays
/// for it and returns once it ended, after what it stored, with the posts the store holds in it; the home floor is
/// published; a slice the sync's stop cuts off moves nothing, and one asked beside a resume ends busy.
@Suite(.serialized, .hangCap)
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

  /// Relay A stops answering once the start's pages ended: the slice runs until the sync stops, and then says only
  /// that. (A relay silent from the start would keep the start's resume running, and the slice would end busy.)
  @Test func aSliceTheSyncStopsMovesNothing() async throws {
    let bed = try SyncWorld.make()
    await bed.discoverAndStart()
    bed.network.state.withLock { $0.relays[Fix.relayA]?.config.neverAnswer = true }
    let slice = Task { await bed.sync.loadOlder(through: Self.through, span: 3600, tapped: true) }
    guard await spin(until: { await bed.sync.machine?.isLoadingOlder == true }) else { return }
    await bed.sync.stop()
    let result = await slice.value
    #expect(result.outcome == .syncStopped)
    #expect(result.askedDownTo == nil)
  }

  /// Relay A never answers, so the start's resume keeps running: a slice asked then returns at once, busy, having sent
  /// nothing and moved nothing.
  @Test func aSliceAskedWhileTheStartsResumeRunsEndsBusy() async throws {
    let bed = try SyncWorld.make(configure: [Fix.relayA: { $0.neverAnswer = true }])
    await bed.discoverAndStart()
    let result = await bed.sync.loadOlder(through: Self.through, span: 3600, tapped: true)
    #expect(result.outcome == .waiting(.busy))
    #expect(!result.sent)
    #expect(result.askedDownTo == nil)
  }

  /// The list shows a post at the slice's upper second: the slice asks that second again, and counts only the posts
  /// below that post. Once the call returned, the machine lets its result go.
  @Test func aSliceCountsOnlyThePostsBelowTheLowestShown() async throws {
    let older = Fix.notes(Fix.authors[0], count: 10, newest: Self.through, step: 60)
    let bed = try SyncWorld.make(notes: [0: older])
    await bed.discoverAndStart()
    let lowest = try #require(older.first)
    let slice = Task {
      await bed.sync.loadOlder(through: Self.through, span: 3600, tapped: true, below: TimelineCursor(lowest))
    }
    guard await spin(until: { await bed.sync.machine?.endSlices.count == 1 }) else { return }
    await bed.settle()
    let result = await slice.value
    #expect(result.outcome == .answered(holes: false, cut: false), "\(result.outcome)")
    #expect(result.posts == older.count - 1)
    await bed.settle()
    #expect(await bed.sync.machine?.endSlices.results.isEmpty == true, "the result was let go once taken")
  }

  /// The store refuses every coverage write once the sync started: relay A answered the slice, but its holes stay,
  /// since nothing it proved was written.
  @Test func aSliceWhoseCoverageWritesFailKeepsItsHoles() async throws {
    let older = Fix.notes(Fix.authors[0], count: 3, newest: Self.through - 100, step: 60)
    let bed = try SyncWorld.make(notes: [0: older])
    await bed.discoverAndStart()
    try await bed.store.database.write { db in
      try db.execute(
        sql: "CREATE TEMP TRIGGER refuse_coverage BEFORE INSERT ON coverage BEGIN SELECT RAISE(FAIL, 'refused'); END")
    }
    let slice = Task { await bed.sync.loadOlder(through: Self.through, span: 3600, tapped: true) }
    guard await spin(until: { await bed.sync.machine?.endSlices.count == 1 }) else { return }
    await bed.settle()
    let result = await slice.value
    #expect(result.outcome == .answered(holes: true, cut: false), "\(result.outcome)")
    #expect(result.posts == older.count)
  }

  /// Relay B starts to require AUTH for reads after the start, and the session is read-only: it closes the slice's
  /// request `auth-required`, the AUTH it asks for cannot be given, so the relay backs off and is listed as one that
  /// cannot serve the account; relay A's part is answered.
  @Test func aReadOnlySessionsAuthRequiredCloseBacksOffAndListsTheRelay() async throws {
    let bed = try SyncWorld.make()
    await bed.discoverAndStart()
    bed.network.state.withLock { $0.relays[Fix.relayB]?.config.authRequiredForReads = true }
    let slice = Task { await bed.sync.loadOlder(through: Self.through, span: 3600, tapped: true) }
    guard await spin(until: { await bed.sync.machine?.endSlices.count == 1 }) else { return }
    await bed.settle()
    let result = await slice.value
    let machine = try #require(await bed.sync.machine)
    #expect(machine.endSlices.backoffs[Fix.relayB] != nil, "\(result.outcome)")
    #expect(await bed.state.relays[Fix.relayB]?.cannotServe != nil)
    guard case .answered = result.outcome else {
      Issue.record("relay A's part is answered: \(result.outcome)")
      return
    }
  }
}
