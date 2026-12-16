import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

@MainActor
struct TimelineStoreTests {
  private func makeStore(resolves: Bool = true) -> TimelineStore {
    TimelineStore(seed: 5, eventCount: 200, timeScale: 1, resolvesEnabled: resolves)
  }

  @Test func appliesAllDueResolvesAsOneBatchPerTick() {
    let store = makeStore()
    var batches: [TimelineApplyBatch] = []
    store.addApplyObserver { batches.append($0) }
    let start = store.currentTime
    for row in store.rows.prefix(30) { store.activate(row.id) }
    let scheduled = store.pendingResolveCount
    #expect(scheduled > 30)
    store.tick(now: start + 10)
    #expect(batches.count == 1)
    #expect(store.pendingResolveCount == 0)
    store.tick(now: start + 11)
    #expect(batches.count == 1, "an empty tick must not produce a batch")
  }

  @Test func activationIsIdempotentAndDisabledForStaticScenario() {
    let store = makeStore()
    let id = store.rows[0].id
    store.activate(id)
    let count = store.pendingResolveCount
    store.activate(id)
    #expect(store.pendingResolveCount == count)
    let staticStore = makeStore(resolves: false)
    staticStore.activate(staticStore.rows[0].id)
    #expect(staticStore.pendingResolveCount == 0)
  }

  @Test func topInsertsAndGapLoadArriveInOneBatch() throws {
    let store = makeStore(resolves: false)
    var batches: [TimelineApplyBatch] = []
    store.addApplyObserver { batches.append($0) }
    let gapID = try #require(store.gapID)
    let before = store.rows.count
    store.enqueue(.insertAtTop(count: 3))
    store.enqueue(.loadGap(gapID, count: 20))
    store.tick(now: store.currentTime + 0.016)
    #expect(batches.count == 1)
    #expect(store.rows.count == before + 3 + 20 - 1)
    #expect(store.newPostsCount == 3)
    #expect(batches[0].insertedIDs.count == 23)
    #expect(batches[0].removedIDs == [gapID])
    #expect(store.index(of: gapID) == nil)
    #expect(store.rows.prefix(3).map(\.id) == batches[0].insertedIDs.prefix(3).map { $0 })
  }

  @Test func growthGateHoldsGrowthUntilAllowed() {
    let store = makeStore()
    let gate = GateBox()
    store.growthGate = { _ in gate.allow }
    for row in store.rows { store.activate(row.id) }
    let start = store.currentTime
    store.tick(now: start + 10)
    #expect(store.rows.allSatisfy { $0.state.extraHeight == 0 })
    #expect(store.pendingResolveCount > 0, "seed 5 should schedule some growth")
    gate.allow = true
    store.tick(now: start + 11)
    #expect(store.pendingResolveCount == 0)
    #expect(store.rows.contains { $0.state.extraHeight > 0 })
  }

  @Test func muteDimsRowsOfTheAuthorOnly() {
    let store = makeStore(resolves: false)
    let author = store.event(store.rows[0].id)?.author.id ?? -1
    store.enqueue(.muteAuthor(authorID: author))
    store.tick(now: store.currentTime + 0.016)
    for row in store.rows {
      #expect(row.state.isDimmedByMute == (store.event(row.id)?.author.id == author))
    }
  }

  @Test func schedulesDependOnlyOnSeedAndRowID() {
    let first = makeStore()
    let second = makeStore()
    let ids = first.rows.prefix(20).map(\.id)
    for id in ids { first.activate(id) }
    for id in ids.reversed() { second.activate(id) }
    first.tick(now: first.currentTime + 10)
    second.tick(now: second.currentTime + 10)
    #expect(first.rows.map(\.state) == second.rows.map(\.state))
  }
}

@MainActor
private final class GateBox {
  var allow = false
}
