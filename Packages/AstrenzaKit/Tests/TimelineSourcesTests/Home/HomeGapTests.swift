import HomeTimeline
import NostrKit
import SyncCore
import Testing
import TimelineRows

@testable import TimelineSources

/// Gap rows of the home timeline and their loads (decision 0002, UX-3): where a gap row sits, its loading state at the
/// same height, the posts a load brings above it, a failed load tappable again with its reason, a closed gap's row
/// leaving, and the hold during a momentum. The anchored gap row's rule in the container is the app's `HomeGapTests`.
@MainActor
struct HomeGapTests {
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

  /// A source given the first page, with `gaps` known before it applies; `hold` set after the first tick.
  private func start(
    gaps: [ClosedRange<Int64>], hold: FakeHold? = nil
  ) -> (HomeTimelineSource, GapRecorder) {
    let source = HomeTimelineSource(authors: [alice, bob])
    let recorder = GapRecorder()
    source.addApplyObserver { recorder.batches.append($0) }
    source.gapLoadRequested = { id, range, _ in recorder.loads.append((id, range)) }
    source.showGaps(gaps)
    source.start(page, cut: false)
    recorder.tick(source)
    source.growthHold = hold
    return (source, recorder)
  }

  private func gapState(_ source: HomeTimelineSource, _ id: TimelineRowID) -> HomeGap? {
    guard case .homeGap(let gap) = source.row(id)?.content else { return nil }
    return gap
  }

  @Test func aKnownGapShowsWithTheFirstRowsAtTheOldestEndOfItsRange() {
    let (source, recorder) = start(gaps: [gap])
    #expect(recorder.batches.count == 1)
    #expect(source.index(of: gapID) == 40)
    #expect(source.rowIDs.count == 61)
    #expect(gapState(source, gapID) == HomeGap(range: gap, load: .idle))
  }

  /// A gap after a week away: one row at the oldest end of its range, below every stored post of the range and above
  /// the older ones, like any other gap.
  @Test func aWeekLongGapIsOneRowAtTheOldestEndOfItsRange() {
    let newest: Int64 = 1_700_000_000
    let week = (newest - 7 * 86_400)...(newest - 3_600)
    let page =
      (0..<30).map { Fix.event(alice, newest - 600 * Int64($0)) }
      + (0..<10).map { Fix.event(alice, week.lowerBound - 1 - 60 * Int64($0)) }
    let source = HomeTimelineSource(authors: [alice, bob])
    let recorder = GapRecorder()
    source.addApplyObserver { recorder.batches.append($0) }
    source.showGaps([week])
    source.start(page, cut: false)
    recorder.tick(source)
    let id = HomeGap.rowID(lowerBound: week.lowerBound)
    #expect(source.index(of: id) == 30)
    #expect(source.rowIDs.count == 41)
    #expect(gapState(source, id) == HomeGap(range: week, load: .idle))
  }

  @Test func aGapReportedLaterWaitsOnScreenLikeALateInsert() {
    let hold = FakeHold()
    let (source, recorder) = start(gaps: [], hold: hold)
    hold.onScreen = true
    source.showGaps([gap])
    recorder.tick(source)
    #expect(source.index(of: gapID) == nil)
    // It waits, and the count of late posts leaves it out (a gap row is no post).
    #expect(source.changes.waitingLate.count == 1)
    #expect(source.waitingLateCount == 0)
    hold.onScreen = false
    recorder.tick(source)
    #expect(source.index(of: gapID) == 40)
  }

  /// The network went while the list stood at its top: nothing is missing between two posts, and no row comes and goes
  /// with every break.
  @Test func aBreakOfTheNetworkHasNoRowUntilAPostStandsAboveIt() {
    let (source, recorder) = start(gaps: [])
    source.showGaps([2_941...3_050], jumps: [TimeAway(3_000...3_050)])
    recorder.tick(source)
    #expect(source.rowIDs.count == 60)
    source.receive([Fix.event(bob, 3_100)])
    recorder.tick(source)
    recorder.tick(source)
    #expect(source.index(of: HomeGap.rowID(lowerBound: 2_941)) == 1)
  }

  /// Back after an absence the reader goes on before the relays answered: the row comes above the newest post read, not
  /// behind them, and stays there whatever they read next.
  @Test func theRowOfAnAbsenceComesAboveWhatWasReadMeanwhileAndStays() {
    let (source, recorder) = start(gaps: [])
    source.receive([Fix.event(bob, 1_500), Fix.event(bob, 2_000)])
    source.showWaitingChanges()
    recorder.tick(source)
    let read = { source.readingAnchor = TimelineAnchor(rowID: source.rowIDs[$0], offset: 0) }
    source.unread.setMarker(Fix.event(alice, 810).homeOrder)
    read(41)
    source.showGaps([941...2_600], jumps: [TimeAway(1_000...2_600)])
    recorder.tick(source)
    let row = HomeGap.rowID(lowerBound: 941)
    #expect(source.index(of: row) == 41)
    #expect(source.post(source.rowIDs[42])?.createdAt == 1_500)
    read(40)
    source.showGaps([941...2_550], jumps: [TimeAway(1_000...2_600)])
    recorder.tick(source)
    #expect(source.index(of: row) == 41)
  }

  @Test func aTapLoadsTheRangeAndShowsTheLoadingStateInPlace() {
    let (source, recorder) = start(gaps: [gap])
    source.loadGap(gapID)
    source.loadGap(gapID)
    #expect(recorder.loads.map(\.0) == [gapID])
    #expect(recorder.loads.first?.1 == gap)
    recorder.tick(source)
    let batch = recorder.batches.last
    #expect(batch?.updatedIDs == [gapID] && batch?.insertedIDs.isEmpty == true && batch?.removedIDs.isEmpty == true)
    #expect(gapState(source, gapID)?.load == .loading)
  }

  /// The posts apply at once even where a late insert would wait on screen: the tap asked for them.
  @Test func theLoadedPostsLandAboveTheGapRowWhichStaysWhileMoreRemains() {
    let hold = FakeHold()
    let (source, recorder) = start(gaps: [gap], hold: hold)
    hold.onScreen = true
    source.loadGap(gapID)
    recorder.tick(source)
    let loaded = [Fix.event(bob, 2_500), Fix.event(bob, 2_400)]
    source.receive(loaded)
    recorder.tick(source)
    #expect(recorder.batches.last?.filledGap == gapID)
    #expect(Array(source.rowIDs[40...42]) == loaded.map { HomeTimelineSource.rowID($0.id) } + [gapID])
    #expect(source.waitingLateCount == 0)
    source.gapLoadEnded(gapID, failure: nil, gaps: [1_001...2_399])
    recorder.tick(source)
    #expect(source.index(of: gapID) == 42)
    #expect(gapState(source, gapID) == HomeGap(range: 1_001...2_399, load: .idle))
  }

  @Test func aFailedLoadComesBackTappableWithItsReason() {
    let (source, recorder) = start(gaps: [gap])
    source.loadGap(gapID)
    recorder.tick(source)
    source.gapLoadEnded(gapID, failure: "A relay could not be reached", gaps: [gap])
    recorder.tick(source)
    #expect(gapState(source, gapID)?.load == .failed("A relay could not be reached"))
    source.loadGap(gapID)
    recorder.tick(source)
    #expect(recorder.loads.count == 2)
    #expect(gapState(source, gapID)?.load == .loading)
  }

  @Test func aClosedGapsRowLeavesAtOnceWithItsLoad() {
    let hold = FakeHold()
    let (source, recorder) = start(gaps: [gap], hold: hold)
    hold.onScreen = true
    source.loadGap(gapID)
    recorder.tick(source)
    source.gapLoadEnded(gapID, failure: nil, gaps: [])
    recorder.tick(source)
    #expect(source.index(of: gapID) == nil)
    #expect(recorder.batches.last?.removedIDs == [gapID])
    #expect(recorder.batches.last?.filledGap == gapID)
  }

  /// The last row of the list: leaving on screen would shorten the list under the reader, so it shows its range loaded
  /// and leaves once off screen.
  @Test func aClosedGapsLastRowShowsItsRangeLoadedAndLeavesOffScreen() {
    let hold = FakeHold()
    let bottom: ClosedRange<Int64> = 100...800
    let bottomID = HomeGap.rowID(lowerBound: bottom.lowerBound)
    let (source, recorder) = start(gaps: [bottom], hold: hold)
    #expect(source.rowIDs.last == bottomID)
    hold.onScreen = true
    source.loadGap(bottomID)
    recorder.tick(source)
    source.gapLoadEnded(bottomID, failure: nil, gaps: [])
    recorder.tick(source)
    #expect(gapState(source, bottomID)?.load == .loaded)
    recorder.tick(source)
    #expect(source.index(of: bottomID) != nil)
    hold.onScreen = false
    recorder.tick(source)
    #expect(source.index(of: bottomID) == nil)
  }

  @Test func aLoadsPostsWaitDuringAMomentumAndApplyAtItsEnd() {
    let hold = FakeHold()
    let (source, recorder) = start(gaps: [gap], hold: hold)
    source.loadGap(gapID)
    recorder.tick(source)
    hold.decelerating = true
    recorder.tick(source)
    source.receive([Fix.event(bob, 2_500)])
    recorder.tick(source)
    #expect(source.rowIDs.count == 61)
    #expect(source.changes.heldCount == 1)
    hold.decelerating = false
    recorder.tick(source)
    #expect(source.rowIDs.count == 62)
    #expect(recorder.batches.last?.filledGap == gapID)
  }

  /// Decision 0002, "Resolvers", by-id reads: a quote card's note looked up by id, written by a followed author and
  /// dated inside a gap row's range, is a late insert above the gap row like any stored post of the range. It waits
  /// while its place is on screen (R11), never applies as a top insert, and the gap row keeps its place, range and
  /// state: a read by id claims no coverage.
  @Test func aLookedUpNoteInsideAGapsRangeIsALateInsertAboveTheGapRow() throws {
    let note = Fix.event(bob, 2_000, content: "bob's quoted note")
    let quote = Fix.event(alice, 2_995, tags: [["q", note.id.hex]], content: "a quote")
    let source = HomeTimelineSource(authors: [alice, bob])
    let recorder = GapRecorder()
    source.addApplyObserver { recorder.batches.append($0) }
    source.showGaps([gap])
    source.start(page + [quote], cut: false)
    recorder.tick(source)
    let hold = FakeHold()
    source.growthHold = hold
    #expect(source.index(of: gapID) == 41)
    #expect(source.post(HomeTimelineSource.rowID(quote.id))?.card?.state == .loading)
    hold.onScreen = true
    source.receive([note])
    recorder.tick(source)
    let noteID = HomeTimelineSource.rowID(note.id)
    // The card shows the note at once (content only); the note's own row waits.
    #expect(source.post(HomeTimelineSource.rowID(quote.id))?.card?.note?.text == "bob's quoted note")
    #expect(source.index(of: noteID) == nil)
    #expect(source.waitingLateCount == 1)
    #expect(recorder.batches.last?.insertedIDs.isEmpty == true)
    #expect(source.index(of: gapID) == 41)
    #expect(gapState(source, gapID) == HomeGap(range: gap, load: .idle))
    hold.onScreen = false
    recorder.tick(source)
    #expect(source.index(of: noteID) == 41)
    #expect(source.lateInsertedIDs.contains(noteID))
    #expect(source.index(of: gapID) == 42)
    #expect(gapState(source, gapID) == HomeGap(range: gap, load: .idle))
  }
}

/// The batches a source applied and the gap loads it asked for.
@MainActor
private final class GapRecorder {
  var batches: [TimelineApplyBatch] = []
  var loads: [(TimelineRowID, ClosedRange<Int64>)] = []
  var time = 1_000.0

  func tick(_ source: HomeTimelineSource) {
    time += 1.0 / 60
    source.tick(now: time)
  }
}
