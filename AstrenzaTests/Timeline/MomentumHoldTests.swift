import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// The momentum hold (plan 4.5 c): the collection controller's latch and both store paths (queued growth
/// mutations and scheduled resolves).
struct MomentumLatchTests {
  @Test func latchHoldsEveryRowUntilTheMomentumEnds() {
    var latch = MomentumLatch()
    let near = TimelineRowID("a")
    let far = TimelineRowID("b")
    do {
      let value = latch.poll(decelerating: true, tracking: false)
      #expect(value == nil)
    }
    // On screen or far from it: every row's growth waits for the end of the momentum.
    do {
      let value = latch.holds(near) { true }
      #expect(value)
    }
    do {
      let value = latch.holds(far) {
        Issue.record("the band is only for the mutant")
        return false
      }
      #expect(value)
    }
    do {
      let value = latch.poll(decelerating: true, tracking: false)
      #expect(value == nil)
    }
    do {
      let value = latch.holds(near) { false }
      #expect(value)
    }
    #expect(latch.heldRows == [near, far])
    do {
      let value = latch.poll(decelerating: false, tracking: false)
      #expect(value == .stopped)
    }
    do {
      let value = latch.holds(near) { true }
      #expect(!value)
    }
    #expect(latch.heldRows.isEmpty)
  }

  @Test func latchReleasesOnTouch() {
    var latch = MomentumLatch()
    _ = latch.poll(decelerating: true, tracking: false)
    do {
      let value = latch.holds(TimelineRowID("a")) { true }
      #expect(value)
    }
    // A touch stops the deceleration; UIKit may still report decelerating for that frame.
    do {
      let value = latch.poll(decelerating: true, tracking: true)
      #expect(value == .touch)
    }
    do {
      let value = latch.holds(TimelineRowID("a")) { true }
      #expect(!value, "no hold while the finger is down")
    }
  }

  @Test func latchNeverHoldsOutsideAMomentum() {
    var latch = MomentumLatch()
    do {
      let value = latch.holds(TimelineRowID("a")) { true }
      #expect(!value, "no momentum yet")
    }
    _ = latch.poll(decelerating: true, tracking: true)
    do {
      let value = latch.holds(TimelineRowID("a")) { true }
      #expect(!value, "a drag is not a momentum")
    }
    #expect(latch.heldRows.isEmpty)
  }

  @Test func latchHoldsInsertsOnlyDuringAMomentum() {
    var latch = MomentumLatch()
    #expect(!latch.holdsStructure, "no momentum yet")
    _ = latch.poll(decelerating: true, tracking: true)
    #expect(!latch.holdsStructure, "a drag is not a momentum")
    _ = latch.poll(decelerating: true, tracking: false)
    #expect(latch.holdsStructure)
    _ = latch.poll(decelerating: false, tracking: false)
    #expect(!latch.holdsStructure)
    var perFrame = MomentumLatch(perFrame: true)
    _ = perFrame.poll(decelerating: true, tracking: false)
    #expect(perFrame.holdsStructure, "the per-frame mutant holds inserts for the whole momentum too")
  }

  @Test func perFrameMutantHoldsOnlyTheBandAndReleasesWhenTheRowLeavesIt() {
    var latch = MomentumLatch(perFrame: true)
    _ = latch.poll(decelerating: true, tracking: false)
    do {
      let value = latch.holds(TimelineRowID("a")) { true }
      #expect(value)
    }
    do {
      let value = latch.holds(TimelineRowID("a")) { false }
      #expect(!value)
    }
    do {
      let value = latch.holds(TimelineRowID("b")) { false }
      #expect(!value)
    }
  }

  /// The refresh control's band closing at the list's top holds every change, decided once at the end of the control:
  /// still above the top, or a finger on the list, keeps it; back at the top with no finger on it ends it, and
  /// everything is released once.
  @Test func aClosingBandHoldsUntilTheListRestsAtItsTop() {
    var latch = MomentumLatch()
    latch.beginClosing()
    #expect(latch.holdsStructure)
    do {
      let value = latch.holds(TimelineRowID("a")) { false }
      #expect(value, "a row's growth during the closing band")
    }
    do {
      let value = latch.poll(decelerating: false, tracking: false, returning: true)
      #expect(value == nil && latch.isClosing, "released above the top")
    }
    do {
      let value = latch.poll(decelerating: false, tracking: true, returning: false)
      #expect(value == nil && latch.isClosing, "released with a finger on the list")
    }
    do {
      let value = latch.poll(decelerating: false, tracking: false, returning: false)
      #expect(value == .stopped)
    }
    #expect(!latch.isHolding && !latch.holdsStructure && latch.heldRows.isEmpty)
    do {
      let value = latch.poll(decelerating: false, tracking: false, returning: false)
      #expect(value == nil, "released twice")
    }
  }

  /// A momentum and a closing band hold together: whichever ends first releases nothing, the other's end releases
  /// everything (a touch that lets the list bounce back during the closing, or a momentum the end interrupts).
  @Test func aMomentumAndAClosingBandReleaseOnlyWhenBothEnded() {
    var bounce = MomentumLatch()
    bounce.beginClosing()
    _ = bounce.poll(decelerating: false, tracking: true, returning: true)
    do {
      let value = bounce.poll(decelerating: true, tracking: false, returning: true)
      #expect(value == nil && bounce.isActive && bounce.isClosing)
    }
    do {
      let value = bounce.poll(decelerating: false, tracking: false, returning: false)
      #expect(value == .stopped && !bounce.isHolding)
    }
    var coasting = MomentumLatch()
    _ = coasting.poll(decelerating: true, tracking: false)
    coasting.beginClosing()
    do {
      let value = coasting.poll(decelerating: false, tracking: false, returning: true)
      #expect(value == nil && coasting.holdsStructure, "the momentum's end released while the band closed")
    }
    do {
      let value = coasting.poll(decelerating: false, tracking: false, returning: false)
      #expect(value == .stopped && !coasting.isHolding)
    }
  }
}

@MainActor
struct MomentumHoldTests {
  // MARK: Store, queued growth mutations

  private func makeStore(resolves: Bool = false) -> TimelineStore {
    TimelineStore(seed: 5, eventCount: 200, timeScale: 1, resolvesEnabled: resolves)
  }

  @Test func heldGrowthMutationStaysHeldUntilTheListStops() {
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
    // The row scrolls away while the list keeps decelerating: still held, and so is its next growth.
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

  @Test func offScreenGrowthAboveTheAnchorIsHeldAndReleasedAtStop() {
    let store = makeStore()
    let hold = FakeHold()
    store.growthHold = hold
    var batches: [TimelineApplyBatch] = []
    store.addApplyObserver { batches.append($0) }
    // The list shows rows 30...40; row 5 is far above the screen (its growth is compensated).
    hold.band = Set(store.rows[30...40].map(\.id))
    let row = store.rows[5].id
    hold.decelerating = true
    store.tick(now: store.currentTime + 0.016)
    store.enqueue(.growth(row, points: 120), request: 9)
    for _ in 0..<10 { store.tick(now: store.currentTime + 0.016) }
    #expect(batches.isEmpty, "off-screen growth applied mid-deceleration")
    #expect(store.heldGrowthCount == 1)
    hold.decelerating = false
    store.tick(now: store.currentTime + 0.016)
    #expect(batches.count == 1 && batches[0].requestIDs == [9])
    #expect(batches.first?.heightChanges[row] == .some(.some(120)))
    #expect(store.holdLog.releases.map(\.reason) == [.stopped])
    #expect(store.holdLog.releasedWhileDecelerating == 0)
  }

  @Test func growthOutsideAMomentumAppliesAtOnce() {
    let store = makeStore()
    let hold = FakeHold()
    store.growthHold = hold
    var batches: [TimelineApplyBatch] = []
    store.addApplyObserver { batches.append($0) }
    let row = store.rows[3].id
    hold.band = [row]
    store.enqueue(.growth(row, points: 25), request: 3)
    store.tick(now: store.currentTime + 0.016)
    // A drag (finger down) is not a momentum either.
    hold.decelerating = true
    hold.tracking = true
    store.enqueue(.growth(row, points: 15), request: 4)
    store.tick(now: store.currentTime + 0.016)
    #expect(batches.map(\.requestIDs) == [[3], [4]])
    #expect(store.holdLog.held == 0)
  }

  @Test func perFrameMutantAppliesGrowthOutsideTheBandAtOnce() {
    let store = makeStore()
    let hold = FakeHold(perFrame: true)
    store.growthHold = hold
    var batches: [TimelineApplyBatch] = []
    store.addApplyObserver { batches.append($0) }
    hold.decelerating = true
    hold.band = [store.rows[0].id]
    store.tick(now: store.currentTime + 0.016)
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
    let start = store.currentTime
    store.tick(now: start + 10)
    let held = store.heldGrowthCount
    #expect(held > 0, "seed 5 should schedule growth on the first 30 rows")
    #expect(store.holdLog.held == held)
    #expect(batches.allSatisfy { $0.heightChanges.isEmpty }, "growth applied mid-deceleration")
    // The harness gate closes (for example the fling's stopping range).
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
final class FakeHold: TimelineGrowthHold {
  var latch: MomentumLatch
  var decelerating = false
  var tracking = false
  var band: Set<TimelineRowID> = []

  init(perFrame: Bool = false) {
    latch = MomentumLatch(perFrame: perFrame)
  }

  func pollMomentum() -> GrowthHoldRelease? { latch.poll(decelerating: decelerating, tracking: tracking) }
  func holds(_ id: TimelineRowID) -> Bool { latch.holds(id) { band.contains(id) } }
  /// `false`: the `insertsNotHeld` mutant's rule.
  var holdsInserts = true
  func holdsStructure() -> Bool { holdsInserts && latch.holdsStructure }
  var releasesPerFrame: Bool { latch.perFrame }
  var scrollState: GrowthHoldScrollState { GrowthHoldScrollState(decelerating: decelerating, tracking: tracking) }
  /// Rule R11: every late change's position is on screen (else off screen).
  var onScreen = false
  func isOnScreen(_ position: TimelineLatePosition) -> Bool { onScreen }
  /// A jump ends the deceleration (the next poll reports the momentum's end).
  func stopMomentum() { decelerating = false }
  /// The rows the resolvers serve (none: no list geometry).
  var window: TimelineResolveWindow?
  func resolveWindow() -> TimelineResolveWindow? { window }
}

@MainActor
private final class GateSwitch {
  var open = true
}
