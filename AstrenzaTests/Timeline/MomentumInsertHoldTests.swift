import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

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

  /// A mute that arrives while a top insert and a gap load are held (decision 0002, M2b-6a/M4): the rows they
  /// insert at the release are dimmed when their author is the muted one, like the rows already shown.
  @Test func muteWhileAnInsertIsHeldDimsTheHeldRows() throws {
    let store = makeStore()
    let hold = FakeHold()
    store.growthHold = hold
    var batches: [TimelineApplyBatch] = []
    store.addApplyObserver { batches.append($0) }
    let gap = try #require(store.gapID)
    // The rows the insert and the gap fill will create (each id prefix has its own seeded stream).
    var upcoming = SyntheticTimeline(seed: 5, count: 200)
    let inserted = upcoming.topInserts.makeEvents(count: 20)
    let filled = upcoming.gapFill.makeEvents(count: 20)
    let author = try #require(inserted.first?.author.id)
    hold.decelerating = true
    store.tick(now: store.currentTime + 0.016)
    store.enqueue(.insertAtTop(count: 20), request: 1)
    store.enqueue(.loadGap(gap, count: 20), request: 2)
    store.tick(now: store.currentTime + 0.016)
    store.enqueue(.muteAuthor(authorID: author), request: 3)
    store.tick(now: store.currentTime + 0.016)
    #expect(batches.map(\.requestIDs) == [[3]] && store.heldGrowthCount == 2, "the mute waited or the insert did not")
    hold.decelerating = false
    store.tick(now: store.currentTime + 0.016)
    #expect(batches.map(\.requestIDs) == [[3], [1, 2]])
    let arrived = Set((inserted + filled).map(\.id))
    let byAuthor = store.rows.filter { arrived.contains($0.id) && store.event($0.id)?.author.id == author }
    let others = store.rows.filter { arrived.contains($0.id) && store.event($0.id)?.author.id != author }
    let heldDimmed = byAuthor.allSatisfy { $0.state.isDimmedByMute }
    let othersDimmed = others.contains { $0.state.isDimmedByMute }
    let allDimmed = store.rows.filter { store.event($0.id)?.author.id == author }.allSatisfy { $0.state.isDimmedByMute }
    #expect(!byAuthor.isEmpty, "no inserted row by the muted author")
    #expect(heldDimmed, "a held row by the muted author is not dimmed")
    #expect(!othersDimmed, "a row by another author is dimmed")
    #expect(allDimmed, "a row by the muted author is not dimmed")
  }

  /// A removal of a post that a held top insert brings (a deletion arriving for a new post during a momentum, F2):
  /// at the stop the insert applies, and the removal, judged only after that batch, removes the post (its
  /// position off screen) or waits under R11 (on screen) until the user asks; it is never dropped and the post
  /// never stays shown without a waiting change.
  @Test(arguments: [false, true])
  func removalOfAHeldNewPostIsJudgedAfterTheInsert(onScreen: Bool) throws {
    let store = makeStore()
    let hold = FakeHold()
    hold.onScreen = onScreen
    store.growthHold = hold
    var batches: [TimelineApplyBatch] = []
    store.addApplyObserver { batches.append($0) }
    var upcoming = SyntheticTimeline(seed: 5, count: 200)
    let post = try #require(upcoming.topInserts.makeEvents(count: 2).first?.id)
    hold.decelerating = true
    store.tick(now: store.currentTime + 0.016)
    store.enqueue(.insertAtTop(count: 2), request: 1)
    store.enqueue(.removeLate(post), request: 2)
    for _ in 0..<5 { store.tick(now: store.currentTime + 0.016) }
    #expect(batches.isEmpty && store.index(of: post) == nil)
    hold.decelerating = false
    store.tick(now: store.currentTime + 0.016)
    store.tick(now: store.currentTime + 0.016)
    #expect(store.lateLog.entry(2)?.reason != .dropped, "the removal was dropped")
    if onScreen {
      #expect(batches.map(\.requestIDs) == [[1]] && store.index(of: post) != nil && store.waitingLateCount == 1)
      store.showWaitingChanges()
      store.tick(now: store.currentTime + 0.016)
      #expect(store.lateLog.entry(2)?.reason == .shownByUser)
    } else {
      #expect(batches.map(\.requestIDs) == [[1], [2]], "\(batches.map(\.requestIDs))")
      #expect(store.lateLog.entry(2)?.reason == .offScreen)
    }
    #expect(store.index(of: post) == nil && store.waitingLateCount == 0, "the deleted post stays shown")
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
    store.enqueue(.muteAuthor(authorID: store.event(store.rows[4].id)?.author.id ?? 0), request: 1)
    store.tick(now: store.currentTime + 0.016)
    #expect(batches.map(\.requestIDs) == [[1]])
    #expect(store.holdLog.held == 0)
  }
}
