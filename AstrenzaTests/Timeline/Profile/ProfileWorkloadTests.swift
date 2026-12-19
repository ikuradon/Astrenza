import Testing

@testable import Astrenza

/// TL-1 on a profile list (decision 0002, "Profiles"): the header's resolves, the bio's "more" and "less", newer posts,
/// deletions, older pages, coverage holes and their gap rows' loads while the list is read, dragged and flung, and the
/// empty list's first load. The anchored post stays within 1 pt, nothing moves rows during a momentum except a page
/// appended above the end row (a "more" asked then waits for its end), R11 holds for the newer posts below the header,
/// the gap rows and removals, the empty list's load applies at once, mobile data mode's load button changes no height,
/// no resolve or end row state changes a height, and no resolver job starts while the list moves.
@MainActor
@Suite(.serialized)
struct ProfileWorkloadTests {
  static let seeds: [UInt64] = [1, 2, 3, 4]

  @Test func theProfileWorkloadHoldsTheAnchorAndTheHoldRules() {
    var totals = ProfileWorkloadSimulation.Tally()
    for seed in Self.seeds {
      let workload = ProfileWorkloadSimulation(seed: seed)
      defer { workload.tearDown() }
      workload.run()
      print(workload.summary)
      #expect(workload.violations.isEmpty, "seed \(seed): \(workload.violations.prefix(5))")
      let tally = workload.tally
      #expect(tally.late > 0 && tally.removed > 0 && tally.headerResolves > 0, "seed \(seed): \(tally)")
      #expect(tally.pages > 0 && tally.failedPages == 1 && tally.bioOpens > 0, "seed \(seed): \(tally)")
      #expect(tally.bioDuringMomentum > 0 && tally.mobileDataFrames > 0, "seed \(seed): \(tally)")
      #expect(tally.holes > 0 && tally.gapRows > 0 && tally.gapTaps > 0, "seed \(seed): \(tally)")
      #expect(tally.emptyOpens == (seed % 2 == 0 ? 1 : 0), "seed \(seed): \(tally)")
      let resolved = workload.resolvers.tally
      #expect(resolved.profiles > 0 && resolved.verdicts > 0 && resolved.pictures > 0, "seed \(seed): \(resolved)")
      totals.bioAboveAnchor += tally.bioAboveAnchor
      totals.bioCloses += tally.bioCloses
      totals.waitingFrames += tally.waitingFrames
      totals.pillTaps += tally.pillTaps
      totals.pillTapsAtTheEnd += tally.pillTapsAtTheEnd
      totals.headerLoadTaps += tally.headerLoadTaps
      totals.holesDuringMomentum += tally.holesDuringMomentum
      totals.gapPosts += tally.gapPosts
      totals.gapFailures += tally.gapFailures
      totals.growths += tally.growths
      totals.mediaGrowths += tally.mediaGrowths
    }
    // Across the seeds the rules were exercised, not only passed.
    #expect(totals.bioAboveAnchor > 0, "the bio never changed while the header was not the anchor")
    #expect(totals.bioCloses > 0, "the bio was never closed")
    #expect(totals.waitingFrames > 0 && totals.pillTaps > 0, "no newer post waited on screen")
    #expect(totals.pillTapsAtTheEnd > 0, "no pill tap removed rows the content needed below the screen's top")
    #expect(totals.headerLoadTaps > 0, "the header avatar's load button was never tapped")
    #expect(totals.holesDuringMomentum > 0, "no hole appeared during a momentum")
    #expect(totals.gapPosts > 0 && totals.gapFailures > 0, "no gap load brought posts, or none failed")
    #expect(totals.growths > 0, "no link card or media box changed its row, declared")
    #expect(totals.mediaGrowths > 0, "no picture without dim sized its box, declared")
  }

  /// Each mutant breaks one rule; the workload must catch it on some seed.
  @Test(arguments: [
    HomeWorkloadTests.MutantCase(home: .headerGrows, expected: .undeclaredHeightChange),
    HomeWorkloadTests.MutantCase(home: .bioUndeclared, expected: .undeclaredHeightChange),
    HomeWorkloadTests.MutantCase(home: .bioIgnoresHold, expected: .heightChangedWhileDecelerating),
    HomeWorkloadTests.MutantCase(home: .profileTopInserts, expected: .lateChangeOnScreen),
    HomeWorkloadTests.MutantCase(home: .profileGapTopInsert, expected: .lateChangeOnScreen),
    HomeWorkloadTests.MutantCase(home: .profileGapIgnoresHold, expected: .structureChangedWhileDecelerating),
    HomeWorkloadTests.MutantCase(home: .profileGapReplacesPosts, expected: .workloadMissing),
    HomeWorkloadTests.MutantCase(home: .profileEndGrows, expected: .undeclaredHeightChange),
    HomeWorkloadTests.MutantCase(home: .profileEmptyLoadLate, expected: .workloadMissing),
    HomeWorkloadTests.MutantCase(home: .resolveGrowsRow, expected: .undeclaredHeightChange),
    HomeWorkloadTests.MutantCase(home: .resolvesWhileMoving, expected: .resolvedWhileMoving),
    HomeWorkloadTests.MutantCase(container: .uncompensated, expected: .anchorMoved),
    HomeWorkloadTests.MutantCase(container: .r11Ignored, expected: .lateChangeOnScreen),
    // A removal's batch leaves the offset past the end; the simulation's UIKit clamps it only at a later layout pass.
    HomeWorkloadTests.MutantCase(container: .endShrinkClamped, expected: .offsetPastEnd),
  ])
  func aMutantFailsTheProfileWorkload(_ mutantCase: HomeWorkloadTests.MutantCase) {
    var caught: [SimulationViolation.Kind] = []
    for seed in Self.seeds {
      let workload = ProfileWorkloadSimulation(
        seed: seed, mutant: mutantCase.container, profileMutant: mutantCase.home)
      defer { workload.tearDown() }
      workload.run()
      caught = workload.violations.map(\.kind)
      if caught.contains(mutantCase.expected) { break }
    }
    #expect(caught.contains(mutantCase.expected), "\(mutantCase.testDescription): \(caught)")
  }
}
