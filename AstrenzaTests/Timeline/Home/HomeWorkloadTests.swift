import Testing

@testable import Astrenza
@testable import TimelineSources

/// TL-1 on real data (decision 0002, M2b-6b): the world loop's home sync feeds the real container through the
/// materializer, with top inserts, late inserts, deletions and profile resolves while the list is read, dragged and
/// flung. The anchored post stays within 1 pt, nothing moves rows during a momentum except an append below the last
/// row, R11 holds for late inserts and removals, held top inserts apply in one batch at the momentum's end, no resolve
/// changes a row's height without declaring it (decision 0002, "Content-sized rows": a link card that resolves, and a
/// single picture without `imeta dim` that loads, change their row, declared, compensated, held during a momentum and
/// applied in the release batch; a stored profile and every other result of the resolvers, other pictures, NIP-05
/// verdicts, quoted and reposted notes looked up by id and their ends, mobile data mode's load buttons, keep it), and
/// no resolver job that waits for its rest starts while the list moves. Gap rows load at every
/// position (UX-3), a picture whose box gets lower at the list's end keeps the post being read with end space
/// (decision 0002, "End of a list"), and a relaunch restores the reading position (UX-2) in a window with a span, whose
/// scan row loads the end its place names (decision 0002, "Gap load").
@MainActor
@Suite(.serialized)
struct HomeWorkloadTests {
  static let seeds: [UInt64] = [1, 2, 3, 4, 5, 6]

  @Test func theRealDataWorkloadHoldsTheAnchorAndTheHoldRules() throws {
    var totals = HomeWorkloadSimulation.Tally()
    var resolverTotals = WorkloadResolvers.Tally()
    for seed in Self.seeds {
      let workload = try HomeWorkloadSimulation(seed: seed)
      defer { workload.tearDown() }
      try workload.run()
      print(workload.summary)
      #expect(workload.violations.isEmpty, "seed \(seed): \(workload.violations.prefix(5))")
      let tally = workload.tally
      #expect(tally.top > 0 && tally.late > 0 && tally.removed > 0 && tally.resolved > 0, "seed \(seed): \(tally)")
      #expect(tally.newestRemovalExercises == 1, "seed \(seed): the newest removal exercise did not run")
      #expect(tally.endShrinks == 1, "seed \(seed): the end shrink exercise did not run")
      #expect(tally.quoteReveals == 1, "seed \(seed): the reveal exercise revealed \(tally.quoteReveals) quote cards")
      #expect(tally.pillTaps > 0 && tally.appended > 0, "seed \(seed): \(tally)")
      #expect(
        tally.jumps == 1 && tally.restoreError != nil && tally.restorePinnedFrames == 60, "seed \(seed): \(tally)")
      // The relaunch opened a window with a span, and its scan row loaded the newer end from the lower half of the
      // screen and the older end from the upper half: once a quarter down, by the upper-half exception, and once as
      // the row the list keeps in place.
      #expect(
        tally.relaunchSpan > 0 && tally.scanEnds == ["newer", "older", "older"] && tally.scanExceptions == 1
          && tally.scanned > 0, "seed \(seed): \(tally)")
      // UX-3: the middle gap's load brought posts, the bottom gap's load relay A's drop stalled came back tappable
      // with a reason, and the load after it closed the gap.
      #expect(
        tally.gapLoads == 3 && tally.filled > 0 && tally.gapFailures == 1 && tally.gapRowsClosed == 1,
        "seed \(seed): \(tally)")
      let resolved = workload.resolvers.tally
      Self.expectResolversRan(resolved, seed: seed)
      resolverTotals.previews += resolved.previews
      resolverTotals.notesStored += resolved.notesStored
      resolverTotals.notesNotFound += resolved.notesNotFound
      resolverTotals.notesFailed += resolved.notesFailed
      resolverTotals.tapped += resolved.tapped
      resolverTotals.missed += resolved.missed
      resolverTotals.tappedLoaded.merge(resolved.tappedLoaded, uniquingKeysWith: +)
      totals.addExercises(of: tally)
    }
    // Across the seeds the rules were exercised, not only passed: top inserts held during a momentum, and late changes
    // that waited on screen under R11.
    #expect(totals.heldTop > 0, "no top insert was held during a momentum")
    #expect(totals.waitingFrames > 0, "no late change waited on screen")
    #expect(totals.jumpHeld > 0, "no badge tap came with a held top insert")
    #expect(resolverTotals.previews > 0, "no link preview resolved")
    Self.expectGrowthsRan(totals)
    // Decision 0002, "Resolvers", by-id reads: lookups stored notes that cards on shown rows waited for, and ended
    // others not found and failed, each a content-only resolve.
    #expect(
      resolverTotals.notesStored > 0 && resolverTotals.notesNotFound > 0 && resolverTotals.notesFailed > 0,
      "note lookups: \(resolverTotals)")
    #expect(resolverTotals.tapped > 0, "no box was tapped in mobile data mode")
    #expect(resolverTotals.missed > 0, "no picture missed the cache in mobile data mode")
    // The taps' pictures came back and applied through the hold, like every result.
    #expect(
      resolverTotals.tappedLoaded[.avatar, default: 0] > 0 && resolverTotals.tappedLoaded[.emoji, default: 0] > 0,
      "no tapped avatar or emoji loaded: \(resolverTotals.tappedLoaded)")
    Self.expectGapLoadsRan(totals)
  }

  /// Across the seeds, the middle gap loaded at every position: on screen, above and below the screen, and as the
  /// anchored row; tapped through the list from the lower half (the newer end) and from the upper half (the older end);
  /// and each end applied with the gap row as the row the list keeps in place: the newer end of the `anchor` exercise
  /// and the older end of the `anchorTapped` one.
  static func expectGapLoadsRan(_ totals: HomeWorkloadSimulation.Tally) {
    let positions: Set<String> = Set(HomeWorkloadSimulation.GapPosition.allCases.map(\.rawValue))
    #expect(Set(totals.gapPositions) == positions, "gap loads at \(totals.gapPositions)")
    #expect(Set(totals.gapTapEnds) == ["newer", "older"], "gap taps through the list loaded \(totals.gapTapEnds)")
    let anchored: Set<String> = Set(totals.gapAnchoredEnds)
    #expect(anchored.contains("newer"), "the anchor exercise never applied a newer end with the gap row kept")
    #expect(anchored.contains("older"), "the anchorTapped exercise never applied an older end with the gap row kept")
    #expect(totals.gapExceptions > 0, "the upperHalfTapped exercise never kept the gap row's lower neighbour")
  }

  /// Across the seeds, link cards grew their rows: declared, above the reading position (so compensated), and held
  /// during a momentum. Media boxes too (single pictures without `dim` took their loaded pictures' size), reposts
  /// (targets took the placeholder's place) and quote cards (notes took the small card's place), some of them notes
  /// only a note lookup stores; and a tap revealed a quote card's note under a content warning.
  static func expectGrowthsRan(_ totals: HomeWorkloadSimulation.Tally) {
    #expect(
      totals.growths > 0 && totals.growthsAboveAnchor > 0,
      "growths \(totals.growths), above the anchor \(totals.growthsAboveAnchor), held \(totals.growthsHeld)")
    #expect(
      totals.linkGrowths > 0 && totals.linkGrowthsHeld > 0,
      "link cards \(totals.linkGrowths), held \(totals.linkGrowthsHeld)")
    #expect(
      totals.mediaGrowths > 0 && totals.mediaGrowthsAboveAnchor > 0 && totals.mediaGrowthsHeld > 0,
      "media growths \(totals.mediaGrowths), above \(totals.mediaGrowthsAboveAnchor), held \(totals.mediaGrowthsHeld)")
    #expect(
      totals.repostGrowths > 0 && totals.repostGrowthsAboveAnchor > 0 && totals.repostGrowthsHeld > 0,
      "reposts \(totals.repostGrowths), above \(totals.repostGrowthsAboveAnchor), held \(totals.repostGrowthsHeld)")
    #expect(totals.repostsLookedUp > 0, "no repost's target a lookup stored grew its row")
    #expect(
      totals.quoteGrowths > 0 && totals.quoteGrowthsAboveAnchor > 0 && totals.quoteGrowthsHeld > 0,
      "quotes \(totals.quoteGrowths), above \(totals.quoteGrowthsAboveAnchor), held \(totals.quoteGrowthsHeld)")
    #expect(totals.quotesLookedUp > 0, "no quote's note a lookup stored grew its row")
    #expect(totals.quoteReveals > 0, "no tap revealed a quote card's note")
  }

  /// The resolvers ran in every seed: profiles stored, verdicts, pictures, note lookups (never started while the list
  /// moved), and with mobile data mode from the launch each kind of load button was tapped (a box's, an avatar's, a
  /// text's) and a tapped avatar and a tapped emoji loaded.
  static func expectResolversRan(_ resolved: WorkloadResolvers.Tally, seed: UInt64) {
    #expect(
      resolved.profiles > 0 && resolved.verdicts > 0 && resolved.pictures > 0 && resolved.failed > 0,
      "seed \(seed): \(resolved)")
    expectTapsLoaded(resolved, seed: seed)
    #expect(resolved.noteLookups > 0, "seed \(seed): no note was looked up")
    #expect(resolved.noteLookupsWhileMoving == 0, "seed \(seed): a note lookup started while the list moved")
  }

  /// The resolver exercises run whatever the frames before them, which stand in for the text layout of another OS
  /// (with these warm-ups, chance left a seed without a failed job, and the forced failure took seed 5's tapped avatar:
  /// the rows on screen, and so the jobs, differ). Every seed has a failed job and a verdict, and an odd seed taps each
  /// kind of load button in mobile data mode and loads a tapped avatar and a tapped emoji.
  @Test(arguments: [(seed: UInt64(4), warmUp: 45), (5, 0), (4, 60), (5, 45)])
  func theResolverExercisesRunWhateverTheFramesBeforeThem(_ run: (seed: UInt64, warmUp: Int)) throws {
    let workload = try HomeWorkloadSimulation(seed: run.seed, warmUpFrames: run.warmUp)
    defer { workload.tearDown() }
    try workload.run()
    #expect(workload.violations.isEmpty, "seed \(run.seed): \(workload.violations.prefix(5))")
    let resolved = workload.resolvers.tally
    #expect(resolved.failed > 0 && resolved.verdicts > 0, "seed \(run.seed): \(resolved)")
    Self.expectTapsLoaded(resolved, seed: run.seed)
  }

  /// With mobile data mode from the launch (an odd seed), each kind of load button was tapped, and a tapped avatar and
  /// a tapped emoji loaded.
  static func expectTapsLoaded(_ resolved: WorkloadResolvers.Tally, seed: UInt64) {
    guard seed % 2 == 1 else { return }
    #expect(
      WorkloadResolvers.LoadButton.allCases.allSatisfy { resolved.buttonTaps[$0, default: 0] > 0 },
      "seed \(seed): not every load button was tapped in mobile data mode: \(resolved)")
    #expect(
      resolved.tappedLoaded[.avatar, default: 0] > 0 && resolved.tappedLoaded[.emoji, default: 0] > 0,
      "seed \(seed): no tapped avatar or emoji loaded: \(resolved)")
  }

  /// The newest removal exercise runs with the newest post on screen whatever the frames before it, which stand in
  /// for timing differences between devices (with these, a top insert applied after the scroll to the top and the
  /// exercise ran off screen, where nothing waits). Only the exercise is judged here; the run above checks the rest.
  @Test(arguments: [(seed: UInt64(5), warmUp: 25), (2, 80), (1, 125)])
  func theNewestRemovalExerciseRunsOnScreen(_ run: (seed: UInt64, warmUp: Int)) throws {
    let workload = try HomeWorkloadSimulation(seed: run.seed, warmUpFrames: run.warmUp)
    defer { workload.tearDown() }
    try workload.run()
    let missed = workload.violations.filter { $0.detail.hasPrefix("newest removal exercise") }
    #expect(missed.isEmpty, "seed \(run.seed): \(missed)")
    #expect(workload.tally.newestRemovalExercises == 1, "seed \(run.seed)")
  }

  /// Decision 0002, "Removed anchor": at seed 6 with a 90-frame warm-up, the pill's tap removes the anchored row
  /// (with the row right below it), and the next surviving row takes the removed row's place, on screen, so the static
  /// phase keeps its anchor. Under the rule before (the `survivorStays` mutant) that row stays where it was, below the
  /// viewport, and the phase loses its anchor. The authors delete the anchored post and the one below it right before
  /// the tap, picked from the live list (`removeAnchoredRows()`), so the case runs whatever the text layout.
  @Test func theSurvivorOfARemovedAnchoredRowTakesItsPlace() throws {
    let workload = try HomeWorkloadSimulation(seed: 6, warmUpFrames: 90, removesAnchorAtPill: true)
    defer { workload.tearDown() }
    try workload.run()
    #expect(workload.anchorRemovals > 0, "the pill's tap removed no anchored row")
    #expect(workload.violations.isEmpty, "\(workload.violations.prefix(5))")

    let mutant = try HomeWorkloadSimulation(
      seed: 6, mutant: .survivorStays, warmUpFrames: 90, removesAnchorAtPill: true)
    defer { mutant.tearDown() }
    try mutant.run(until: [.anchorLost, .anchorMoved])
    let kinds = Set(mutant.violations.map(\.kind))
    #expect(!kinds.isDisjoint(with: [.anchorLost, .anchorMoved]), "survivorStays: \(mutant.violations.prefix(3))")
  }

  /// Each mutant breaks one rule; the workload must catch it on some seed.
  @Test(
    .checksTheTestTools,
    arguments: [
      MutantCase(home: .deletionsAtOnce, expected: .lateChangeOnScreen),
      MutantCase(home: .boundsFollowDeletions, expected: .lateChangeOnScreen),
      MutantCase(container: .uncompensated, expected: .anchorMoved),
      MutantCase(home: .resolveGrowsRow, expected: .undeclaredHeightChange),
      MutantCase(home: .notFoundCardShrinks, expected: .undeclaredHeightChange),
      MutantCase(home: .pictureGrowsRow, expected: .undeclaredHeightChange),
      MutantCase(home: .linkGrowthUndeclared, expected: .undeclaredHeightChange),
      MutantCase(home: .linkGrowthIgnoresHold, expected: .heightChangedWhileDecelerating),
      MutantCase(container: .growthUncompensated, expected: .anchorMoved),
      MutantCase(home: .mediaGrowthUndeclared, expected: .undeclaredHeightChange),
      MutantCase(home: .mediaGrowthIgnoresHold, expected: .heightChangedWhileDecelerating),
      // Link pages name nothing, so the only growth left to leave uncompensated is the media boxes' and the reposts'.
      MutantCase(container: .growthUncompensated, expected: .anchorMoved, only: .media),
      MutantCase(home: .repostGrowthUndeclared, expected: .undeclaredHeightChange),
      MutantCase(home: .repostGrowthIgnoresHold, expected: .heightChangedWhileDecelerating),
      MutantCase(home: .quoteGrowthUndeclared, expected: .undeclaredHeightChange),
      MutantCase(home: .quoteGrowthIgnoresHold, expected: .heightChangedWhileDecelerating),
      MutantCase(home: .quoteRevealUndeclared, expected: .undeclaredHeightChange),
      // Neither pages nor media pictures name a size: the only growth left is the reposts' targets and the quotes' notes.
      MutantCase(container: .growthUncompensated, expected: .anchorMoved, only: .cards),
      MutantCase(home: .resolvesWhileMoving, expected: .resolvedWhileMoving),
      MutantCase(container: .r11Ignored, expected: .lateChangeOnScreen),
      MutantCase(container: .insertsNotHeld, expected: .structureChangedWhileDecelerating),
      MutantCase(container: .endShrinkClamped, expected: .anchorMoved),
      MutantCase(home: .unreadIgnoresReading, expected: .unreadMiscounted),
      MutantCase(home: .restoreOffByOne, expected: .restoreMissed),
      MutantCase(home: .fillBelowGap, expected: .gapMisplaced),
      MutantCase(home: .spanNotCounted, expected: .unreadMiscounted),
      MutantCase(home: .rowShowsUnread, expected: .scanMissed),
      MutantCase(home: .spanPostsAsLateInserts, expected: .scanMissed),
      MutantCase(container: .endByEntryEdge, expected: .scanMissed),
      MutantCase(container: .olderEndKeepsAbove, expected: .anchorMoved),
      MutantCase(home: .gapOlderKeepsAbove, expected: .anchorMoved),
    ])
  func aMutantFailsTheWorkload(_ mutantCase: MutantCase) throws {
    let (mutant, homeMutant, expected) = (mutantCase.container, mutantCase.home, mutantCase.expected)
    var caught: [SimulationViolation.Kind] = []
    for seed in Self.seeds {
      let workload = try HomeWorkloadSimulation(
        seed: seed, mutant: mutant, homeMutant: homeMutant, pagesNameNothing: mutantCase.only != nil,
        picturesNameNoSize: mutantCase.only == .cards)
      defer { workload.tearDown() }
      try workload.run(until: [expected])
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
    /// The only growth the run has: every link page names nothing, so no link card grows; for the cards, no media
    /// picture names a size either.
    var only: OnlyGrowth?

    var testDescription: String {
      "\(container.map { "\($0)" } ?? home.map { "\($0)" } ?? "none")\(only.map { " (\($0.rawValue) only)" } ?? "") "
        + "-> \(expected.rawValue)"
    }
  }

  enum OnlyGrowth: String, Sendable {
    case media
    /// The cards' notes: a repost's target, a quote's note.
    case cards
  }
}
