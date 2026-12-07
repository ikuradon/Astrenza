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
    #expect(exercise.farGrowth == 1, "no growth far above the screen before the drag back")
    #expect(exercise.restoreError != nil, "no restore measured")
  }

  /// Each probe sensitivity mutant fails the simulation, in every seed tried, by the rule it breaks.
  @Test(arguments: [
    (CollectionTimelineMutant.late, SimulationViolation.Kind.anchorMoved),
    (.partial, .anchorMoved),
    (.uncompensated, .anchorMoved),
    (.perFrameHold, .heightChangedWhileDecelerating),
  ])
  func mutantIsCaught(_ mutant: CollectionTimelineMutant, by kind: SimulationViolation.Kind) {
    for seed in ContainerSimulationTests.mutantSeeds {
      let result = ScenarioSimulation.run(seed: seed, mutant: mutant)
      print(result.summary)
      #expect(result.violations.contains { $0.kind == kind }, "mutant \(mutant.rawValue) passed seed \(seed)")
    }
  }

  static let mutantSeeds: [UInt64] = [1, 2, 3]
}
