import Testing

@testable import Astrenza

/// TL-1 on real data (decision 0002, M2b-6b): the world loop's home sync feeds the real container through the
/// materializer, with top inserts, late inserts, deletions and profile resolves while the list is read, dragged and
/// flung. The anchored post stays within 1 pt, nothing moves rows during a momentum except an append below the last
/// row, R11 holds for late inserts and removals, held top inserts apply in one batch at the momentum's end, and no
/// resolve changes a row's height.
@MainActor
@Suite(.serialized)
struct HomeWorkloadTests {
  static let seeds: [UInt64] = [1, 2, 3, 4, 5, 6]

  @Test func theRealDataWorkloadHoldsTheAnchorAndTheHoldRules() throws {
    var totals = HomeWorkloadSimulation.Tally()
    for seed in Self.seeds {
      let workload = try HomeWorkloadSimulation(seed: seed)
      defer { workload.tearDown() }
      try workload.run()
      print(workload.summary)
      #expect(workload.violations.isEmpty, "seed \(seed): \(workload.violations.prefix(5))")
      let tally = workload.tally
      #expect(tally.top > 0 && tally.late > 0 && tally.removed > 0 && tally.resolved > 0, "seed \(seed): \(tally)")
      #expect(tally.newestRemovalExercises == 1, "seed \(seed): the newest removal exercise did not run")
      #expect(tally.pillTaps > 0 && tally.appended > 0, "seed \(seed): \(tally)")
      totals.heldTop += tally.heldTop
      totals.waitingFrames += tally.waitingFrames
      totals.lateWaited += tally.lateWaited
    }
    // Across the seeds the rules were exercised, not only passed: top inserts held during a momentum, and late changes
    // that waited on screen under R11.
    #expect(totals.heldTop > 0, "no top insert was held during a momentum")
    #expect(totals.waitingFrames > 0, "no late change waited on screen")
  }

  /// Each mutant breaks one rule; the workload must catch it on some seed.
  @Test(arguments: [
    MutantCase(home: .deletionsAtOnce, expected: .lateChangeOnScreen),
    MutantCase(home: .boundsFollowDeletions, expected: .lateChangeOnScreen),
    MutantCase(container: .uncompensated, expected: .anchorMoved),
    MutantCase(home: .resolveGrowsRow, expected: .undeclaredHeightChange),
    MutantCase(home: .repostCardGrows, expected: .undeclaredHeightChange),
    MutantCase(container: .r11Ignored, expected: .lateChangeOnScreen),
    MutantCase(container: .insertsNotHeld, expected: .structureChangedWhileDecelerating),
  ])
  func aMutantFailsTheWorkload(_ mutantCase: MutantCase) throws {
    let (mutant, homeMutant, expected) = (mutantCase.container, mutantCase.home, mutantCase.expected)
    var caught: [SimulationViolation.Kind] = []
    for seed in Self.seeds {
      let workload = try HomeWorkloadSimulation(seed: seed, mutant: mutant, homeMutant: homeMutant)
      defer { workload.tearDown() }
      try workload.run()
      caught = workload.violations.map(\.kind)
      if caught.contains(expected) { break }
    }
    #expect(caught.contains(expected), "\(String(describing: mutant)) \(String(describing: homeMutant)): \(caught)")
  }

  /// A mutant of the container or of the home source, and the violation the workload must report for it.
  struct MutantCase: Sendable, CustomTestStringConvertible {
    var container: CollectionTimelineMutant?
    var home: HomeTimelineMutant?
    let expected: SimulationViolation.Kind

    var testDescription: String {
      "\(container.map { "\($0)" } ?? home.map { "\($0)" } ?? "none") -> \(expected.rawValue)"
    }
  }
}
