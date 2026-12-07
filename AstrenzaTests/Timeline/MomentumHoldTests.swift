import Testing
import TimelineSpikeKit

@testable import Astrenza

/// The momentum hold (plan 4.5 c): the collection controller's latch and both store paths (queued growth
/// mutations and scheduled resolves).
@MainActor
struct MomentumHoldTests {
  // MARK: Latch

  @Test func latchHoldsARowThatLeavesTheBandUntilTheMomentumEnds() {
    var latch = MomentumLatch()
    let row = TimelineRowID("a")
    do {
      let value = latch.poll(decelerating: true, tracking: false)
      #expect(value == nil)
    }
    do {
      let value = latch.holds(row, inBand: true)
      #expect(value)
    }
    // The row scrolled away from the screen; the list still decelerates.
    do {
      let value = latch.poll(decelerating: true, tracking: false)
      #expect(value == nil)
    }
    do {
      let value = latch.holds(row, inBand: false)
      #expect(value)
    }
    do {
      let value = latch.poll(decelerating: false, tracking: false)
      #expect(value == .stopped)
    }
    do {
      let value = latch.holds(row, inBand: false)
      #expect(!value)
    }
    #expect(latch.heldRows.isEmpty)
  }

  @Test func latchReleasesOnTouch() {
    var latch = MomentumLatch()
    _ = latch.poll(decelerating: true, tracking: false)
    do {
      let value = latch.holds(TimelineRowID("a"), inBand: true)
      #expect(value)
    }
    // A touch stops the deceleration; UIKit may still report decelerating for that frame.
    do {
      let value = latch.poll(decelerating: true, tracking: true)
      #expect(value == .touch)
    }
    do {
      let value = latch.holds(TimelineRowID("a"), inBand: true)
      #expect(!value, "no hold while the finger is down")
    }
  }

  @Test func latchNeverHoldsOutsideTheBandOrOutsideAMomentum() {
    var latch = MomentumLatch()
    do {
      let value = latch.holds(TimelineRowID("a"), inBand: true)
      #expect(!value, "no momentum yet")
    }
    _ = latch.poll(decelerating: true, tracking: true)
    do {
      let value = latch.holds(TimelineRowID("a"), inBand: true)
      #expect(!value, "a drag is not a momentum")
    }
    _ = latch.poll(decelerating: true, tracking: false)
    do {
      let value = latch.holds(TimelineRowID("b"), inBand: false)
      #expect(!value)
    }
    #expect(latch.heldRows.isEmpty)
  }

  @Test func perFrameMutantReleasesWhenTheRowLeavesTheBand() {
    var latch = MomentumLatch(perFrame: true)
    _ = latch.poll(decelerating: true, tracking: false)
    do {
      let value = latch.holds(TimelineRowID("a"), inBand: true)
      #expect(value)
    }
    do {
      let value = latch.holds(TimelineRowID("a"), inBand: false)
      #expect(!value)
    }
  }

  // MARK: Store, queued growth mutations

  private func makeStore(resolves: Bool = false) -> TimelineStore {
    TimelineStore(seed: 5, eventCount: 200, timeScale: 1, resolvesEnabled: resolves)
  }

  @Test func heldGrowthMutationStaysHeldWhenItsRowLeavesTheBandMidDeceleration() {
    let store = makeStore()
    let hold = FakeHold()
    store.growthHold = hold
    var batches: [TimelineApplyBatch] = []
    store.addApplyObserver { batches.append($0) }
    let row = store.rows[10].id
    var time = store.currentTime
    func tick() {
      time += 1.0 / 60
      store.tick(now: time)
    }
    hold.decelerating = true
    hold.band = [row]
    store.enqueue(.growth(row, points: 40), request: 1)
    tick()
    #expect(batches.isEmpty)
    #expect(store.heldGrowthCount == 1)
    // The row leaves the band while the list keeps decelerating: still held, and so is its next growth.
    hold.band = []
    for _ in 0..<5 { tick() }
    store.enqueue(.growth(row, points: 30), request: 2)
    tick()
    #expect(batches.isEmpty, "held growth was released mid-deceleration")
    #expect(store.heldGrowthCount == 2)
    #expect(store.holdLog.released == 0)
    // The list stops: everything applies in one batch in the first tick.
    hold.decelerating = false
    tick()
    #expect(batches.count == 1)
    #expect(batches.first?.requestIDs == [1, 2])
    #expect(batches.first?.heightChanges[row] == .some(.some(70)))
    #expect(store.heldGrowthCount == 0)
    #expect(store.holdLog.held == 2)
    #expect(store.holdLog.released == 2)
    #expect(store.holdLog.releasedWhileDecelerating == 0)
    #expect(store.holdLog.releases.map(\.reason) == [.stopped])
    #expect(store.holdLog.heldRequests == [1, 2] && store.holdLog.releasedRequests == [1, 2])
  }

  @Test func touchReleasesHeldGrowth() {
    let store = makeStore()
    let hold = FakeHold()
    store.growthHold = hold
    var batches: [TimelineApplyBatch] = []
    store.addApplyObserver { batches.append($0) }
    let row = store.rows[3].id
    hold.decelerating = true
    hold.band = [row]
    store.enqueue(.growth(row, points: 25), request: 7)
    store.tick(now: store.currentTime + 0.016)
    #expect(batches.isEmpty)
    hold.tracking = true
    var released: [GrowthHoldLog.Release] = []
    store.onHoldRelease = { released.append($0) }
    store.tick(now: store.currentTime + 0.016)
    #expect(batches.count == 1 && batches[0].requestIDs == [7])
    #expect(released.map(\.reason) == [.touch])
    #expect(released.first?.whileDecelerating == false)
  }

  @Test func growthOfRowsOutsideTheBandAppliesAtOnce() {
    let store = makeStore()
    let hold = FakeHold()
    store.growthHold = hold
    var batches: [TimelineApplyBatch] = []
    store.addApplyObserver { batches.append($0) }
    hold.decelerating = true
    hold.band = [store.rows[0].id]
    store.enqueue(.growth(store.rows[40].id, points: 25), request: 3)
    store.tick(now: store.currentTime + 0.016)
    #expect(batches.count == 1 && batches[0].requestIDs == [3])
    #expect(store.holdLog.held == 0)
  }

  // MARK: Store, scheduled resolves

  @Test func heldResolvesStayHeldUntilTheMomentumEndsAndBypassTheGateThen() {
    let store = makeStore(resolves: true)
    let hold = FakeHold()
    store.growthHold = hold
    let gate = GateSwitch()
    store.growthGate = { _ in gate.open }
    var batches: [TimelineApplyBatch] = []
    store.addApplyObserver { batches.append($0) }
    for row in store.rows.prefix(30) { store.activate(row.id) }
    hold.decelerating = true
    hold.band = Set(store.rows.prefix(30).map(\.id))
    let start = store.currentTime
    store.tick(now: start + 10)
    let held = store.heldGrowthCount
    #expect(held > 0, "seed 5 should schedule growth on the first 30 rows")
    #expect(store.holdLog.held == held)
    #expect(batches.allSatisfy { $0.heightChanges.isEmpty }, "growth applied mid-deceleration")
    // The rows leave the band, and the harness gate closes (for example the fling's stopping range).
    hold.band = []
    gate.open = false
    store.tick(now: start + 10.1)
    #expect(store.heldGrowthCount == held)
    // The list stops: the gate admitted this growth, the list only deferred it.
    hold.decelerating = false
    let before = batches.count
    store.tick(now: start + 10.2)
    #expect(batches.count == before + 1)
    #expect(!batches[before].heightChanges.isEmpty)
    #expect(store.heldGrowthCount == 0)
    #expect(store.holdLog.released == held && store.holdLog.releasedWhileDecelerating == 0)
  }

  @Test func perFrameMutantReleasesMidDeceleration() {
    let store = makeStore()
    let hold = FakeHold(perFrame: true)
    store.growthHold = hold
    var batches: [TimelineApplyBatch] = []
    store.addApplyObserver { batches.append($0) }
    let row = store.rows[10].id
    hold.decelerating = true
    hold.band = [row]
    store.enqueue(.growth(row, points: 40), request: 1)
    store.tick(now: store.currentTime + 0.016)
    #expect(batches.isEmpty)
    hold.band = []
    store.tick(now: store.currentTime + 0.016)
    #expect(batches.count == 1)
    #expect(store.holdLog.releasedWhileDecelerating == 1)
    #expect(store.holdLog.releases.map(\.reason) == [.perFrame])
  }

  @Test func heldGrowthIsReleasedWhenTheListGoesAway() {
    let store = makeStore()
    var batches: [TimelineApplyBatch] = []
    store.addApplyObserver { batches.append($0) }
    do {
      let hold = FakeHold()
      store.growthHold = hold
      hold.decelerating = true
      hold.band = [store.rows[2].id]
      store.enqueue(.growth(store.rows[2].id, points: 20), request: 4)
      store.tick(now: store.currentTime + 0.016)
      #expect(store.heldGrowthCount == 1)
    }
    store.tick(now: store.currentTime + 0.016)
    #expect(store.heldGrowthCount == 0)
    #expect(batches.count == 1)
    #expect(store.holdLog.releases.map(\.reason) == [.detached])
  }
}

/// A list hold driven by the test: the collection controller's latch over a scripted scroll state.
@MainActor
private final class FakeHold: TimelineGrowthHold {
  var latch: MomentumLatch
  var decelerating = false
  var tracking = false
  var band: Set<TimelineRowID> = []

  init(perFrame: Bool = false) {
    latch = MomentumLatch(perFrame: perFrame)
  }

  func pollMomentum() -> GrowthHoldRelease? { latch.poll(decelerating: decelerating, tracking: tracking) }
  func holds(_ id: TimelineRowID) -> Bool { latch.holds(id, inBand: band.contains(id)) }
  var releasesPerFrame: Bool { latch.perFrame }
  var isDecelerating: Bool { decelerating && !tracking }
}

@MainActor
private final class GateSwitch {
  var open = true
}
