import Testing

@testable import Astrenza
@testable import TimelineSources

/// The automatic backfill on real data (decision 0002, "Backfill after an absence"): the workload ends with a return on
/// a free path instead of the gap loads, and the backfill loads the middle gap row on screen (once it left the screen),
/// above it, below it, and while a fling coasts, without moving the anchored post or applying anything during the
/// momentum.
extension HomeWorkloadTests {
  static let backfillSeeds: [UInt64] = [1, 2, 3, 4]

  @Test func theBackfillMovesNothingOnScreenWhereverItsGapRowIs() throws {
    var positions: [String] = []
    for seed in Self.backfillSeeds {
      let workload = try HomeWorkloadSimulation(seed: seed, backfills: true)
      defer { workload.tearDown() }
      try workload.run()
      print(workload.summary)
      #expect(workload.violations.isEmpty, "seed \(seed): \(workload.violations.prefix(5))")
      #expect(workload.tally.backfillLoaded == 1, "seed \(seed): \(workload.tally)")
      positions += workload.tally.backfillPositions
    }
    #expect(
      Set(positions) == Set(HomeWorkloadSimulation.BackfillPosition.allCases.map(\.rawValue)),
      "backfills at \(positions)")
  }

  /// The list tells the sync no gap row is on screen: the backfill loads the row on screen. Late inserts and gap loads
  /// apply while the list decelerates: what the backfill brings during the fling moves rows.
  @Test(
    .checksTheTestTools,
    arguments: [
      BackfillMutantCase(home: .gapsNeverOnScreen, expected: .gapBackfilledOnScreen, phase: "backfill-onScreen"),
      BackfillMutantCase(
        container: .insertsNotHeld, expected: .structureChangedWhileDecelerating, phase: "backfill-fling"),
    ])
  func aBackfillMutantFailsTheWorkload(_ mutantCase: BackfillMutantCase) throws {
    var caught: [String] = []
    for seed in Self.backfillSeeds {
      let workload = try HomeWorkloadSimulation(
        seed: seed, mutant: mutantCase.container, homeMutant: mutantCase.home, backfills: true)
      defer { workload.tearDown() }
      try workload.run()
      caught = workload.violations.filter { $0.phase == mutantCase.phase }.map(\.kind.rawValue)
      if caught.contains(mutantCase.expected.rawValue) { break }
    }
    #expect(caught.contains(mutantCase.expected.rawValue), "\(mutantCase.testDescription): \(caught)")
  }

  /// A mutant, the violation the backfill exercise must report for it, and the phase it must report it in.
  struct BackfillMutantCase: Sendable, CustomTestStringConvertible {
    var container: CollectionTimelineMutant?
    var home: HomeTimelineMutant?
    let expected: SimulationViolation.Kind
    let phase: String

    var testDescription: String {
      "\(container.map { "\($0)" } ?? home.map { "\($0)" } ?? "none") -> \(expected.rawValue) in \(phase)"
    }
  }
}
