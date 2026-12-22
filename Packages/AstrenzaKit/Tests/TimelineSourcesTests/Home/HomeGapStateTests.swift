import HomeTimeline
import NostrKit
import SyncCore
import Testing
import TimelineRows

@testable import TimelineSources

/// The state a gap row shows when the sync's gaps change under it (decision 0002, UX-3): a load that moved the gap's
/// oldest end hands the tapped row's state to the gap that remains, in the same batch.
@MainActor
struct HomeGapStateTests {
  typealias Fix = HomeFixtures
  let alice = Fix.key(1)
  let bob = Fix.key(2)
  /// The missing range: between the newer posts (3000 down to 2610) and the older ones (1000 down to 810).
  let gap: ClosedRange<Int64> = 1_001...2_600
  var gapID: TimelineRowID { HomeGap.rowID(lowerBound: gap.lowerBound) }

  private var page: [Event] {
    (0..<40).map { Fix.event(alice, 3_000 - 10 * Int64($0)) }
      + (0..<20).map { Fix.event(alice, 1_000 - 10 * Int64($0)) }
  }

  /// A source given the first page with `gaps` known, under `hold` (the source keeps it weakly) with every row on
  /// screen.
  private func start(gaps: [ClosedRange<Int64>], hold: FakeHold) -> (HomeTimelineSource, StateRecorder) {
    let source = HomeTimelineSource(authors: [alice, bob])
    let recorder = StateRecorder()
    source.addApplyObserver { recorder.batches.append($0) }
    source.gapLoadRequested = { id, range, _ in recorder.loads.append((id, range)) }
    source.showGaps(gaps)
    source.start(page, cut: false)
    recorder.tick(source)
    hold.onScreen = true
    source.growthHold = hold
    return (source, recorder)
  }

  private func gapState(_ source: HomeTimelineSource, _ id: TimelineRowID) -> HomeGap? {
    guard case .homeGap(let gap) = source.row(id)?.content else { return nil }
    return gap
  }

  /// Relay A missed 1001...1500 and relay B 1400...2600: one row. A loads its part, B fails (or pages only its top), so
  /// the sync reports 1500...2600. The row at 1500 replaces the tapped one in the same batch, with its reason (or
  /// tappable), not waiting as a late insert while the tapped row is gone.
  @Test(arguments: ["A relay could not be reached", nil] as [String?])
  func aLoadThatMovesTheGapsOldestEndHandsItsRowToTheGapLeft(failure: String?) {
    let hold = FakeHold()
    let (source, recorder) = start(gaps: [gap], hold: hold)
    let remaining: ClosedRange<Int64> = 1_500...2_600
    let remainingID = HomeGap.rowID(lowerBound: remaining.lowerBound)
    source.loadGap(gapID)
    recorder.tick(source)
    source.receive([Fix.event(bob, 1_200)])
    recorder.tick(source)
    source.gapLoadEnded(gapID, failure: failure, gaps: [remaining])
    recorder.tick(source)
    let batch = recorder.batches.last
    #expect(batch?.removedIDs == [gapID])
    #expect(batch?.insertedIDs == [remainingID])
    #expect(source.index(of: gapID) == nil)
    #expect(gapState(source, remainingID) == HomeGap(range: remaining, load: failure.map { .failed($0) } ?? .idle))
    #expect(source.changes.waitingLate.isEmpty)
    #expect(hold.onScreen, "every row is on screen, where a late insert waits")
    // It sits at the oldest end of what is left: below the posts of 2600 down to 1500, above the loaded post.
    let loaded = HomeTimelineSource.rowID(Fix.event(bob, 1_200).id)
    #expect(source.index(of: remainingID) == 40)
    #expect(source.index(of: loaded) == 41)
    source.loadGap(remainingID)
    #expect(recorder.loads.last?.0 == remainingID)
    #expect(recorder.loads.last?.1 == remaining)
  }

  /// During a momentum neither moves: the tapped row and the row that takes its place change in one batch after it.
  @Test func theHandOverWaitsForAMomentumAndAppliesInOneBatch() {
    let hold = FakeHold()
    let (source, recorder) = start(gaps: [gap], hold: hold)
    let remaining: ClosedRange<Int64> = 1_500...2_600
    let remainingID = HomeGap.rowID(lowerBound: remaining.lowerBound)
    source.loadGap(gapID)
    recorder.tick(source)
    hold.decelerating = true
    source.gapLoadEnded(gapID, failure: "A relay could not be reached", gaps: [remaining])
    recorder.tick(source)
    #expect(source.index(of: gapID) != nil)
    #expect(source.index(of: remainingID) == nil)
    #expect(source.changes.waitingLate.isEmpty)
    hold.decelerating = false
    recorder.tick(source)
    #expect(recorder.batches.last?.removedIDs == [gapID])
    #expect(recorder.batches.last?.insertedIDs == [remainingID])
    #expect(gapState(source, remainingID)?.load == .failed("A relay could not be reached"))
  }

  /// A resume closed the gap while its row is on screen: the row waits like a late removal and shows its range loaded,
  /// disabled, in place; a tap loads nothing. Off screen it leaves; reported again, it is tappable again.
  @Test(arguments: [false, true])
  func aGapTheSyncStoppedReportingShowsItsRangeLoadedInPlace(reportedAgain: Bool) {
    let hold = FakeHold()
    let (source, recorder) = start(gaps: [gap], hold: hold)
    source.showGaps([])
    recorder.tick(source)
    #expect(source.index(of: gapID) == 40)
    #expect(gapState(source, gapID) == HomeGap(range: gap, load: .loaded))
    #expect(recorder.batches.last?.updatedIDs == [gapID] && recorder.batches.last?.removedIDs.isEmpty == true)
    source.loadGap(gapID)
    #expect(recorder.loads.isEmpty)
    if reportedAgain {
      source.showGaps([gap])
      recorder.tick(source)
      #expect(gapState(source, gapID) == HomeGap(range: gap, load: .idle))
      source.loadGap(gapID)
      #expect(recorder.loads.map(\.0) == [gapID])
    } else {
      hold.onScreen = false
      recorder.tick(source)
      #expect(source.index(of: gapID) == nil)
    }
  }

  /// The sync reports the gap left while the load still runs (the usual order: the fill's ranges end before the load
  /// returns): its row waits as a late insert, since every row is on screen. When the load ends, that waiting insert
  /// stops waiting and the row takes the tapped row's place, once.
  @Test func aGapLeftReportedDuringTheLoadStopsWaitingAndAppliesOnce() {
    let hold = FakeHold()
    let (source, recorder) = start(gaps: [gap], hold: hold)
    let remaining: ClosedRange<Int64> = 1_500...2_600
    let remainingID = HomeGap.rowID(lowerBound: remaining.lowerBound)
    source.loadGap(gapID)
    recorder.tick(source)
    source.showGaps([remaining])
    recorder.tick(source)
    #expect(source.changes.waitingLate.count == 1, "the gap left waits as a late insert")
    #expect(gapState(source, gapID)?.load == .loading)
    source.gapLoadEnded(gapID, failure: nil, gaps: [remaining])
    recorder.tick(source)
    #expect(recorder.batches.last?.removedIDs == [gapID])
    #expect(recorder.batches.last?.insertedIDs == [remainingID])
    #expect(source.changes.waitingLate.isEmpty)
    let applied = recorder.batches.count
    hold.onScreen = false
    for _ in 0..<5 { recorder.tick(source) }
    #expect(source.rowIDs.filter { $0 == remainingID }.count == 1)
    #expect(recorder.batches[applied...].allSatisfy { !$0.insertedIDs.contains(remainingID) }, "inserted once")
  }

  /// One relay's resume closed its part of the row's range, another relay's did not: the sync reports 1500...2600 with
  /// no load. Posts are still missing, so the row never shows its range loaded: off screen, the row at 1500 replaces it
  /// in one batch (after a momentum), tappable.
  @Test(arguments: [false, true])
  func aGapWhoseOldestEndMovesWithoutALoadIsReplacedInOneBatch(momentum: Bool) {
    let hold = FakeHold()
    let (source, recorder) = start(gaps: [gap], hold: hold)
    hold.onScreen = false
    let remaining: ClosedRange<Int64> = 1_500...2_600
    let remainingID = HomeGap.rowID(lowerBound: remaining.lowerBound)
    hold.decelerating = momentum
    source.showGaps([remaining])
    recorder.tick(source)
    if momentum {
      #expect(gapState(source, gapID) == HomeGap(range: gap, load: .idle))
      #expect(source.index(of: remainingID) == nil)
      hold.decelerating = false
      recorder.tick(source)
    }
    #expect(recorder.batches.last?.removedIDs == [gapID])
    #expect(recorder.batches.last?.insertedIDs == [remainingID])
    #expect(source.index(of: gapID) == nil)
    #expect(source.index(of: remainingID) == 40)
    #expect(gapState(source, remainingID) == HomeGap(range: remaining, load: .idle))
    #expect(source.changes.waitingLate.isEmpty)
    #expect(!recorder.batches.contains { $0.updatedIDs.contains(gapID) }, "the row never showed its range loaded")
    source.loadGap(remainingID)
    #expect(recorder.loads.last?.1 == remaining)
  }

  /// A relay that never answers moves the gap's oldest end down with every slice of older posts. A row on screen stays
  /// where it is and still loads its range at a tap; the exchange comes once the row is off screen.
  @Test func aGapRowOnScreenStaysWhileItsOldestEndMoves() {
    let hold = FakeHold()
    let (source, recorder) = start(gaps: [gap], hold: hold)
    let rows = source.rowIDs
    let grown: ClosedRange<Int64> = 900...2_600
    source.showGaps([grown])
    for _ in 0..<3 { recorder.tick(source) }
    #expect(source.rowIDs == rows, "rows on screen moved with no action of the user's")
    #expect(gapState(source, gapID) == HomeGap(range: gap, load: .idle))
    hold.onScreen = false
    recorder.tick(source)
    let grownID = HomeGap.rowID(lowerBound: grown.lowerBound)
    #expect(recorder.batches.last?.removedIDs == [gapID] && recorder.batches.last?.insertedIDs == [grownID])

    let (tapped, taps) = start(gaps: [gap], hold: hold)
    tapped.showGaps([grown])
    taps.tick(tapped)
    tapped.loadGap(gapID)
    taps.tick(tapped)
    #expect(taps.loads.map(\.1) == [gap] && gapState(tapped, gapID)?.load == .loading)
    tapped.gapLoadEnded(gapID, failure: nil, gaps: [900...1_000])
    taps.tick(tapped)
    #expect(tapped.index(of: gapID) == nil)
  }

  /// The tapped row is the last row and its load moved the gap's oldest end: the row left takes its place in the same
  /// batch, with the load's reason, and no row says its range loaded.
  @Test func aTappedLastRowWhoseLoadMovedTheOldestEndIsReplacedInOneBatch() {
    let hold = FakeHold()
    let bottom: ClosedRange<Int64> = 100...800
    let bottomID = HomeGap.rowID(lowerBound: bottom.lowerBound)
    let remaining: ClosedRange<Int64> = 400...800
    let remainingID = HomeGap.rowID(lowerBound: remaining.lowerBound)
    let (source, recorder) = start(gaps: [bottom], hold: hold)
    #expect(source.rowIDs.last == bottomID)
    source.loadGap(bottomID)
    recorder.tick(source)
    source.gapLoadEnded(bottomID, failure: "A relay could not be reached", gaps: [remaining])
    recorder.tick(source)
    #expect(recorder.batches.last?.removedIDs == [bottomID])
    #expect(recorder.batches.last?.insertedIDs == [remainingID])
    #expect(source.rowIDs.last == remainingID)
    #expect(gapState(source, remainingID)?.load == .failed("A relay could not be reached"))
    #expect(source.index(of: bottomID) == nil, "the tapped row does not stay below, saying its range loaded")
    #expect(source.changes.waitingLate.isEmpty)
  }

  /// The sync stopped reporting the gap because every relay of two of its authors is down: the row waits in place,
  /// disabled and in the same slot, saying how many people's posts can't be loaded, never that its range loaded. An
  /// author missing only outside the row's range is not counted. When a relay connects the gap is reported again and
  /// the row is tappable.
  @Test func aGapWhoseAuthorsAreListedUnreachableSaysSoInPlace() {
    let hold = FakeHold()
    let (source, recorder) = start(gaps: [gap], hold: hold)
    source.showGaps([], unreachable: [[1_500...1_800], [900...1_100, 2_000...2_100], [5_000...5_100]])
    recorder.tick(source)
    #expect(source.index(of: gapID) == 40)
    #expect(gapState(source, gapID) == HomeGap(range: gap, load: .unreachable(2)))
    #expect(recorder.batches.last?.updatedIDs == [gapID] && recorder.batches.last?.removedIDs.isEmpty == true)
    source.loadGap(gapID)
    #expect(recorder.loads.isEmpty)
    source.showGaps([gap])
    recorder.tick(source)
    #expect(gapState(source, gapID) == HomeGap(range: gap, load: .idle))
    source.loadGap(gapID)
    #expect(recorder.loads.map(\.0) == [gapID])
  }

  /// The tap's end reaches the sync with the row's range, an older end with the row's span; a tap that names none
  /// asks for the newer end.
  @Test(arguments: [HomeLoadEnd.newer, .older])
  func aTapAsksForTheEndItNames(end: HomeLoadEnd) {
    let hold = FakeHold()
    let (source, recorder) = start(gaps: [gap], hold: hold)
    var asked: [GapEnd] = []
    source.gapLoadRequested = { id, range, end in
      recorder.loads.append((id, range))
      asked.append(end)
    }
    source.loadGap(gapID, end: end)
    source.gapLoadEnded(gapID, failure: "A relay could not be reached", gaps: [gap])
    recorder.tick(source)
    source.loadGap(gapID)
    #expect(asked == [end == .older ? .older(span: 3_600) : .newer, .newer])
    #expect(recorder.loads.map(\.1) == [gap, gap])
  }
}

/// The batches a source applied and the gap loads it asked for.
@MainActor
private final class StateRecorder {
  var batches: [TimelineApplyBatch] = []
  var loads: [(TimelineRowID, ClosedRange<Int64>)] = []
  var time = 1_000.0

  func tick(_ source: HomeTimelineSource) {
    time += 1.0 / 60
    source.tick(now: time)
  }
}
