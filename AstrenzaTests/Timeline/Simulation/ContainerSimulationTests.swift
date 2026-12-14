import Foundation
import Testing
import TimelineSpikeKit

@testable import Astrenza

/// The deterministic tier of the timeline gate (plan 4.5 b, c): the real collection container, stepped frame
/// by frame with a test clock through every workload of the synthetic scenario. Same verdict on every run,
/// whatever the machine's speed.
@MainActor
@Suite(.serialized)
struct ContainerSimulationTests {
  @Test(arguments: 1...20)
  func anchorStaysAndGrowthIsHeldWhileDecelerating(seed: Int) {
    let result = ScenarioSimulation.run(seed: UInt64(seed))
    print(result.summary)
    #expect(result.violations.isEmpty, "\(result.violations.prefix(8).map(\.description))")
    let exercise = result.exercise
    // Every workload kind was exercised (a run that skipped one would pass vacuously).
    #expect(exercise.growthAbove > 0, "no growth above the anchor")
    #expect(exercise.growthBelow > 0, "no growth at or below the anchor")
    #expect(exercise.topInsertedRows > 0, "no top insert")
    #expect(exercise.gapRowsInserted > 0, "no gap load")
    #expect(abs(exercise.expandGrowth) >= 1, "the expand did not change the row's height")
    #expect(exercise.dynamicTypeChanges == 2, "a Dynamic Type change did not change a row's height")
    #expect(exercise.mutedRows > 0, "no muted row")
    #expect(exercise.scripted > 0 && exercise.dragged > 0, "no scroll")
    #expect(exercise.holds.count == 2, "\(exercise.holds)")
    #expect(exercise.holds.first?.hasPrefix("stopped") == true && exercise.holds.last?.hasPrefix("touch") == true)
    #expect(exercise.heldInsertRows > 0, "the fling's insert exercise was not held and released at the stop")
    #expect(exercise.farGrowth == 1, "no growth far above the screen before the drag back")
    #expect(exercise.lateApplied == 2 && exercise.lateWaiting == 2, "the late exercise did not run in full")
    #expect(exercise.restoreError != nil, "no restore measured")
  }

  /// Each probe sensitivity mutant fails the simulation, in every seed tried, by the rule it breaks.
  @Test(arguments: [
    (CollectionTimelineMutant.late, SimulationViolation.Kind.anchorMoved),
    (.partial, .anchorMoved),
    (.uncompensated, .anchorMoved),
    (.perFrameHold, .heightChangedWhileDecelerating),
    (.r11Ignored, .lateChangeOnScreen),
  ])
  func mutantIsCaught(_ mutant: CollectionTimelineMutant, by kind: SimulationViolation.Kind) {
    for seed in ContainerSimulationTests.mutantSeeds {
      let result = ScenarioSimulation.run(seed: seed, mutant: mutant, until: kind)
      print(result.summary)
      #expect(result.violations.contains { $0.kind == kind }, "mutant \(mutant.rawValue) passed seed \(seed)")
    }
  }

  static let mutantSeeds: [UInt64] = [1, 2, 3]

  /// The static phases exercise the container's own R6 pick (`currentReference()`): with the pick broken (the
  /// `wrongPick` mutant, two rows below R6's), the Dynamic Type change moves the R6 anchor in every seed tried,
  /// a resolve or an expansion does too (whichever lands between the two rows), and the static phases record
  /// at least 100 violations per seed. A setup jump holds no restored reference that would stand in for the
  /// pick (only a relaunch restore does); with one, the static phases passed with the pick broken.
  @Test func brokenPickFailsTheStaticPhases() {
    for seed in ContainerSimulationTests.mutantSeeds {
      let result = ScenarioSimulation.run(seed: seed, mutant: .wrongPick)
      print(result.summary)
      let phases = result.violations.filter { $0.kind == .anchorMoved }.map(\.phase)
      func failed(_ names: String...) -> Bool { phases.contains { phase in names.contains { phase.hasSuffix($0) } } }
      #expect(failed("dynamicType"), "seed \(seed): the broken pick passed dynamicType")
      #expect(failed("resolves", "expandBelowAnchor"), "seed \(seed): the broken pick passed resolves and expand")
      let staticCount = phases.filter { phase in
        ["resolves", "expandBelowAnchor", "dynamicType"].contains { phase.hasSuffix($0) }
      }.count
      #expect(staticCount >= 100, "seed \(seed): \(staticCount) static-phase violations with the broken pick")
    }
  }

  /// The `insertsNotHeld` mutant (top inserts and gap loads applied mid-deceleration, the rule before decision
  /// 0002) fails every seed: the fling's insert exercise applies while the list decelerates.
  @Test(arguments: 1...20)
  func insertsNotHeldFails(seed: Int) {
    let result = ScenarioSimulation.run(
      seed: UInt64(seed), mutant: .insertsNotHeld, until: .structureChangedWhileDecelerating)
    print(result.summary)
    #expect(
      result.violations.contains { $0.kind == .structureChangedWhileDecelerating },
      "mutant insertsNotHeld passed seed \(seed)")
  }

  /// A jump that takes the pinned row off screen while the commanded scroll keeps it in view is caught: the
  /// uncompensated mutant (seed 1, no resolves, e00100 at +40 pt, a moving phase whose 1 pt scroll comes with
  /// +1800 pt on e00099 above it) pushes e00100 below the screen, where the 1 pt scroll puts it at +39 pt. The
  /// real container keeps it there.
  @Test(arguments: [nil, CollectionTimelineMutant.uncompensated])
  func growthThatPushesThePinOffScreen(mutant: CollectionTimelineMutant?) {
    let sim = ContainerSimulation(seed: 1, mutant: mutant)
    defer { sim.tearDown() }
    let store = sim.store
    store.resolvesEnabled = false
    let pinned = TimelineRowID("e00100")
    store.requestRestore(TimelineAnchor(rowID: pinned, offset: 40), holdsPosition: false)
    sim.controller.applyPendingRestore()
    sim.idle(8)
    sim.begin("growth above while scrolling", moving: true)
    sim.step(scroll: 1) { store.enqueue(.growth(TimelineRowID("e00099"), points: 1_800)) }
    let row = sim.visibleRows().first { $0.rowID == pinned }
    if mutant == nil {
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
      #expect(row.map { abs($0.minY - Double(sim.viewport.minY) - 39) < 1e-6 } == true, "\(sim.state())")
    } else {
      #expect(row == nil, "the mutant left e00100 on screen")
      #expect(
        sim.violations.contains { $0.kind == .anchorMoved && $0.detail.hasPrefix("e00100 left the viewport") },
        "\(sim.violations.map(\.description))")
    }
  }

  /// A batch that grows the pinned row in the frame whose scroll takes that row past the ruler (seed 1, no resolves,
  /// e00100 pinned at the ruler, scrolled 10 pt beyond its height while it grows by 300 pt and the row two below it
  /// by 200 pt): the container compensates against R6's pick of the layout the batch met, the next row, 10 pt above
  /// the ruler, and the pinned row grows upwards off screen. The check follows that row and passes the container;
  /// compensating against nothing, or against the row two below R6's (its growth moves R6's row), fails on it.
  @Test(arguments: [nil, CollectionTimelineMutant.uncompensated, .wrongPick])
  func pinnedRowThatGrowsAsTheScrollTakesItAway(mutant: CollectionTimelineMutant?) throws {
    let sim = ContainerSimulation(seed: 1, mutant: mutant)
    defer { sim.tearDown() }
    let store = sim.store
    store.resolvesEnabled = false
    let pinned = TimelineRowID("e00100")
    store.requestRestore(TimelineAnchor(rowID: pinned, offset: 0), holdsPosition: false)
    sim.controller.applyPendingRestore()
    sim.idle(8)
    sim.begin("pinned row grows as it scrolls away", moving: true)
    #expect(sim.pinnedRow == pinned, "\(sim.state())")
    let index = try #require(sim.controller.indexByID[pinned])
    let next = sim.controller.ids[index + 1]
    let grownBelow = sim.controller.ids[index + 2]
    let height = sim.controller.layout.heights[index]
    sim.step(scroll: height + 10) {
      store.enqueue(.growth(pinned, points: 300))
      store.enqueue(.growth(grownBelow, points: 200))
    }
    #expect(sim.frameBatches.contains { $0.heightChanges.keys.contains(pinned) }, "\(sim.state())")
    if mutant == nil {
      #expect(!sim.visibleRows().contains { $0.rowID == pinned }, "e00100 still on screen: \(sim.state())")
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
      #expect(sim.pinnedRow == next, "\(sim.state())")
      #expect(sim.offset(of: next).map { abs($0 + 10) < 1e-6 } == true, "\(sim.state())")
    } else {
      #expect(
        sim.violations.contains { $0.kind == .anchorMoved && $0.detail.hasPrefix("\(next.rawValue) off by") },
        "\(sim.violations.map(\.description))")
    }
  }

  /// The same frame, with the batch that grows the pinned row also removing R6's pick of the layout it met (seed 1, no
  /// resolves, e00100 pinned at the ruler and the next row's removal waiting under R11; one frame scrolls 10 pt beyond
  /// the pinned row's height, shows the waiting removal and grows the pinned row by 5 pt): the container puts the row
  /// below the removed one where the removed row was, 10 pt above the ruler. The check judges that row there; the
  /// `survivorStays` mutant, which leaves it where it was, fails on it.
  @Test(arguments: [nil, CollectionTimelineMutant.survivorStays])
  func pinnedRowThatGrowsAsTheScrollTakesItAwayWhileTheNextRowIsRemoved(mutant: CollectionTimelineMutant?) throws {
    let sim = ContainerSimulation(seed: 1, mutant: mutant)
    defer { sim.tearDown() }
    let store = sim.store
    store.resolvesEnabled = false
    let pinned = TimelineRowID("e00100")
    store.requestRestore(TimelineAnchor(rowID: pinned, offset: 0), holdsPosition: false)
    sim.controller.applyPendingRestore()
    sim.idle(8)
    let index = try #require(sim.controller.indexByID[pinned])
    let removed = sim.controller.ids[index + 1]
    let survivor = sim.controller.ids[index + 2]
    store.enqueue(.removeLate(removed), request: 1)
    sim.idle(5)
    #expect(store.waitingLateCount == 1, "the removal did not wait")
    sim.begin("pinned row grows as it scrolls away, the next row removed", moving: true)
    #expect(sim.pinnedRow == pinned, "\(sim.state())")
    let height = sim.controller.layout.heights[index]
    sim.step(scroll: height + 10, userAction: true) {
      store.showWaitingChanges()
      store.enqueue(.growth(pinned, points: 5))
    }
    #expect(
      sim.frameBatches.contains { $0.heightChanges.keys.contains(pinned) && $0.removedIDs.contains(removed) },
      "\(sim.state())")
    if mutant == nil {
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
      #expect(sim.pinnedRow == survivor, "\(sim.state())")
      #expect(sim.offset(of: survivor).map { abs($0 + 10) < 1e-6 } == true, "\(sim.state())")
    } else {
      #expect(
        sim.violations.contains { $0.kind == .anchorMoved && $0.detail.hasPrefix("\(survivor.rawValue) off by") },
        "\(sim.violations.map(\.description))")
    }
  }

  /// A frame whose scroll takes the pinned row off screen, with a batch that grows another row (seed 1, no resolves,
  /// e00100 pinned at the ruler and scrolled 20 pt past its height while the row three below it grows by 20 pt), is a
  /// frame the check cannot judge: no rule hands the pin over at that batch. The check reports it, unless the test
  /// states that it expects that cause.
  @Test(arguments: [false, true])
  func aBatchInAFrameTheCheckCannotJudgeIsReported(expected: Bool) throws {
    let sim = ContainerSimulation(seed: 1)
    defer { sim.tearDown() }
    let store = sim.store
    store.resolvesEnabled = false
    let pinned = TimelineRowID("e00100")
    store.requestRestore(TimelineAnchor(rowID: pinned, offset: 0), holdsPosition: false)
    sim.controller.applyPendingRestore()
    sim.idle(8)
    if expected { sim.expectedUnjudged[.leftByScroll] = "the test scrolls the pinned row away in one frame" }
    sim.begin("scroll the pinned row away with a batch", moving: true)
    #expect(sim.pinnedRow == pinned, "\(sim.state())")
    let index = try #require(sim.controller.indexByID[pinned])
    let grown = sim.controller.ids[index + 3]
    sim.step(scroll: sim.controller.layout.heights[index] + 20) { store.enqueue(.growth(grown, points: 20)) }
    #expect(sim.frameBatches.contains { $0.heightChanges.keys.contains(grown) }, "\(sim.state())")
    #expect(sim.judgedRow == nil, "\(sim.state())")
    let reported = sim.violations.filter {
      $0.kind == .unjudgedBatchFrame && $0.detail.hasPrefix("leftByScroll: \(pinned.rawValue)")
    }
    #expect(reported.count == (expected ? 0 : 1), "\(sim.violations.map(\.description))")
    #expect(sim.violations.count == reported.count, "\(sim.violations.map(\.description))")
  }
}
