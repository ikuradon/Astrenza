import Testing
import TimelineSpikeKit

@testable import Astrenza

/// The momentum hold for top inserts and gap loads (decision 0002 "Hold"): the store holds them under the list's
/// latch like growth and applies them in the release batch.
@MainActor
struct MomentumInsertHoldTests {
  private func makeStore() -> TimelineStore {
    TimelineStore(seed: 5, eventCount: 200, timeScale: 1, resolvesEnabled: false)
  }

  /// A top insert and a gap load enqueued while the list decelerates wait with the held growth and apply,
  /// in hold order, in the one release batch of the first tick after the list stops.
  @Test func topInsertAndGapLoadWaitForTheStop() throws {
    let store = makeStore()
    let hold = FakeHold()
    store.growthHold = hold
    var batches: [TimelineApplyBatch] = []
    store.addApplyObserver { batches.append($0) }
    let gap = try #require(store.gapID)
    let row = store.rows[10].id
    let rowCount = store.rows.count
    hold.decelerating = true
    store.tick(now: store.currentTime + 0.016)
    store.enqueue(.insertAtTop(count: 3), request: 1)
    store.enqueue(.loadGap(gap, count: 12), request: 2)
    store.enqueue(.growth(row, points: 30), request: 3)
    for _ in 0..<10 { store.tick(now: store.currentTime + 0.016) }
    #expect(batches.isEmpty, "an insert, gap load or growth applied mid-deceleration")
    #expect(store.rows.count == rowCount && store.gapID == gap)
    // The "N new" count is not held: it counts the held insert at arrival, and not again at the release.
    #expect(store.newPostsCount == 3, "the N new count waited with the held insert")
    #expect(store.holdLog.items.map(\.kind) == [.insert, .gapLoad, .growth])
    #expect(store.holdLog.items.map(\.rowID) == [TimelineRowID(""), gap, row])
    #expect(store.holdLog.items.map(\.count) == [3, 12, nil])
    #expect(store.holdLog.items.map(\.points) == [nil, nil, 30])
    hold.decelerating = false
    store.tick(now: store.currentTime + 0.016)
    #expect(batches.count == 1)
    let batch = try #require(batches.first)
    #expect(batch.requestIDs == [1, 2, 3])
    #expect(batch.insertedIDs.count == 15 && batch.removedIDs == [gap])
    #expect(batch.heightChanges[row] == .some(.some(30)))
    #expect(store.rows.count == rowCount + 14 && store.gapID == nil && store.newPostsCount == 3)
    #expect(store.holdLog.releases.map(\.reason) == [.stopped])
    #expect(store.holdLog.releases.first?.rowIDs == [TimelineRowID(""), gap, row])
    #expect(store.holdLog.released == 3 && store.holdLog.releasedWhileDecelerating == 0)
  }

  @Test func touchReleasesAHeldTopInsert() {
    let store = makeStore()
    let hold = FakeHold()
    store.growthHold = hold
    var batches: [TimelineApplyBatch] = []
    store.addApplyObserver { batches.append($0) }
    hold.decelerating = true
    store.tick(now: store.currentTime + 0.016)
    store.enqueue(.insertAtTop(count: 2), request: 5)
    store.tick(now: store.currentTime + 0.016)
    #expect(batches.isEmpty && store.heldGrowthCount == 1)
    hold.tracking = true
    store.tick(now: store.currentTime + 0.016)
    #expect(batches.map(\.requestIDs) == [[5]] && batches.first?.insertedIDs.count == 2)
    #expect(store.holdLog.releases.map(\.reason) == [.touch])
  }

  /// The `insertsNotHeld` mutant's rule: a top insert and a gap load apply at once mid-deceleration (growth is
  /// still held).
  @Test func insertsNotHeldAppliesThemMidDeceleration() throws {
    let store = makeStore()
    let hold = FakeHold()
    hold.holdsInserts = false
    store.growthHold = hold
    var batches: [TimelineApplyBatch] = []
    store.addApplyObserver { batches.append($0) }
    let gap = try #require(store.gapID)
    hold.decelerating = true
    store.tick(now: store.currentTime + 0.016)
    store.enqueue(.insertAtTop(count: 2), request: 1)
    store.enqueue(.loadGap(gap, count: 5), request: 2)
    store.tick(now: store.currentTime + 0.016)
    #expect(batches.map(\.requestIDs) == [[1, 2]])
    #expect(store.holdLog.held == 0)
  }

  /// Mute changes no layout: it applies at once during a momentum.
  @Test func muteIsNotHeld() {
    let store = makeStore()
    let hold = FakeHold()
    store.growthHold = hold
    var batches: [TimelineApplyBatch] = []
    store.addApplyObserver { batches.append($0) }
    hold.decelerating = true
    store.tick(now: store.currentTime + 0.016)
    store.enqueue(.muteAuthor(authorID: store.rows[4].event.author.id), request: 1)
    store.tick(now: store.currentTime + 0.016)
    #expect(batches.map(\.requestIDs) == [[1]])
    #expect(store.holdLog.held == 0)
  }
}
