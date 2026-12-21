import HomeTimeline
import NostrKit
import SyncCore
import Testing
import TimelineRows

@testable import TimelineSources

/// A gap row's older end (decision 0002, "Gap load"): an upper-half tap asks the sync for a slice from the oldest end
/// of the row's range, as long as the row's span; the posts the slice brings are parked as they are stored and apply
/// in one batch when the load ended, with the row's new state (the gap left takes the row's place above them, or a
/// cut slice's hole keeps the row right above the post below it), named as filled from the older end. The span starts
/// at an hour, doubles after a slice that brought few posts and left no hole, halves after a cut one, stays within an
/// hour and a day, and is kept per row and carried to the row that takes its place. A profile list's gap row loads its
/// newer end whatever end the list picked. The newer end is the existing rule (`HomeGapTests`, `HomeGapStateTests`).
@MainActor
struct HomeGapOlderEndTests {
  typealias Fix = HomeFixtures
  let alice = Fix.key(1)
  let bob = Fix.key(2)
  /// The missing range: between the newer posts (20000 down to 19610) and the older ones (1000 down to 810).
  let gap: ClosedRange<Int64> = 1_001...19_600
  var gapID: TimelineRowID { HomeGap.rowID(lowerBound: gap.lowerBound) }
  /// The post right below the gap row: the row's lower neighbour.
  var below: TimelineRowID { post(alice, 1_000) }

  private var page: [Event] {
    (0..<40).map { Fix.event(alice, 20_000 - 10 * Int64($0)) }
      + (0..<20).map { Fix.event(alice, 1_000 - 10 * Int64($0)) }
  }

  private func post(_ author: PublicKey, _ second: Int64) -> TimelineRowID {
    HomeTimelineSource.rowID(Fix.event(author, second).id)
  }

  /// A source given the first page with `gaps` known, under `hold` with every row on screen (a late insert waits).
  private func start(
    gaps: [ClosedRange<Int64>], hold: FakeHold, mutant: HomeTimelineMutant? = nil
  ) -> (HomeTimelineSource, OlderEndRecorder) {
    let source = HomeTimelineSource(authors: [alice, bob], mutant: mutant)
    let recorder = OlderEndRecorder()
    _ = TimelineOrderWatch(source, recordsIssues: mutant == nil)
    source.addApplyObserver { recorder.batches.append($0) }
    source.gapLoadRequested = { id, range, end in recorder.loads.append(GapLoadRequest(id: id, range: range, end: end))
    }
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

  /// The upper-half tap asks the slice of the row's first span (an hour) from the row's oldest end; the lower-half tap
  /// asks the whole range from its newer end, as before.
  @Test func anUpperHalfTapAsksASliceOfTheRowsSpanAndALowerHalfTapTheWholeRange() {
    let hold = FakeHold()
    let (source, recorder) = start(gaps: [gap], hold: hold)
    #expect(source.acceptsOlderEnd(for: gapID))
    source.loadGap(gapID, end: .older)
    #expect(recorder.loads.count == 1)
    #expect(recorder.loads.first?.id == gapID)
    #expect(recorder.loads.first?.range == gap)
    #expect(recorder.loads.first?.end == .older(span: 3_600))
    #expect(source.gapEnds.loads[gap.lowerBound]?.slice == 1_001...4_601)
    source.gapLoadEnded(gapID, failure: "A relay could not be reached", gaps: [gap])
    recorder.tick(source)
    source.loadGap(gapID, end: .newer)
    #expect(recorder.loads.last?.range == gap)
    #expect(recorder.loads.last?.end == .newer)
    #expect(source.gapEnds.loads.isEmpty)
  }

  /// The slice's posts arrive in two batches and wait, parked: no row changes while relays answer, and a post of the
  /// range above the slice is no post of the load (a late insert, waiting on screen). When the load ended, one batch
  /// brings every parked post above the row's lower neighbour, removes the tapped row and inserts the gap left above
  /// the posts, and names the tapped row as filled from the older end. The `olderFillInPieces` mutant applies each
  /// batch as it comes; the `gapOlderKeepsAbove` mutant names no end.
  @Test(arguments: [nil, HomeTimelineMutant.olderFillInPieces, .gapOlderKeepsAbove])
  func anOlderEndsPostsApplyInOneBatchWhenItEnds(mutant: HomeTimelineMutant?) {
    let hold = FakeHold()
    let (source, recorder) = start(gaps: [gap], hold: hold, mutant: mutant)
    let remaining: ClosedRange<Int64> = 4_602...19_600
    let remainingID = HomeGap.rowID(lowerBound: remaining.lowerBound)
    let loaded = [Fix.event(bob, 4_000), Fix.event(bob, 2_500), Fix.event(bob, 1_500)]
    let elsewhere = Fix.event(bob, 10_000)
    source.loadGap(gapID, end: .older)
    recorder.tick(source)
    let before = recorder.batches.count
    source.receive([loaded[0], elsewhere])
    recorder.tick(source)
    source.receive(Array(loaded[1...]))
    recorder.tick(source)
    let shownEarly = loaded.filter { source.index(of: HomeTimelineSource.rowID($0.id)) != nil }
    if mutant == .olderFillInPieces {
      #expect(shownEarly.count == 3, "the mutant parked the posts")
      #expect(recorder.batches.count == before + 2)
      return
    }
    #expect(shownEarly.isEmpty, "a post of the older end showed before the load ended")
    #expect(recorder.batches.count == before, "a batch applied while relays answered")
    #expect(gapState(source, gapID)?.load == .loading)
    #expect(source.index(of: HomeTimelineSource.rowID(elsewhere.id)) == nil)
    #expect(source.changes.waitingLate.count == 1, "the post above the slice waits as a late insert")

    source.gapLoadEnded(gapID, failure: nil, gaps: [remaining])
    recorder.tick(source)

    #expect(recorder.batches.count == before + 1)
    let batch = recorder.batches.last
    #expect(batch?.removedIDs == [gapID])
    #expect(Set(batch?.insertedIDs ?? []) == Set([remainingID] + loaded.map { HomeTimelineSource.rowID($0.id) }))
    #expect(batch?.filledGaps.contains(gapID) == true)
    if mutant == .gapOlderKeepsAbove {
      #expect(batch?.end(of: gapID) == .newer, "the mutant named the older end")
      return
    }
    #expect(batch?.end(of: gapID) == .older)
    let rows = source.rowIDs
    let index = rows.firstIndex(of: below)
    #expect(index.map { Array(rows[($0 - 4)..<$0]) } == [remainingID] + loaded.map { HomeTimelineSource.rowID($0.id) })
    #expect(gapState(source, remainingID) == HomeGap(range: remaining, load: .idle))
    #expect(source.gapEnds.spans[remaining.lowerBound] == 7_200, "a slice of three posts doubles the span it carries")
  }

  /// The slice covered what was left: the row leaves in the batch of the posts, and no row takes its place.
  @Test func aSliceThatLoadsTheWholeRangeLeavesNoRow() {
    let hold = FakeHold()
    let small: ClosedRange<Int64> = 1_001...3_000
    let (source, recorder) = start(gaps: [small], hold: hold)
    let id = HomeGap.rowID(lowerBound: small.lowerBound)
    source.loadGap(id, end: .older)
    #expect(recorder.loads.last?.end == .older(span: 3_600))
    source.receive([Fix.event(bob, 2_000)])
    recorder.tick(source)
    source.gapLoadEnded(id, failure: nil, gaps: [])
    recorder.tick(source)
    #expect(recorder.batches.last?.removedIDs == [id])
    #expect(recorder.batches.last?.insertedIDs == [post(bob, 2_000)])
    #expect(recorder.batches.last?.end(of: id) == .older)
    #expect(source.rowIDs.allSatisfy { HomeGap.lowerBound(of: $0) == nil })
  }

  /// A slice cut short by a relay's budget pages newest first inside it, so its hole is next to the reader: the row
  /// keeps its id with the hole's range, right above its lower neighbour, below the posts the slice brought, and the gap
  /// above the slice takes a row of its own above them, in the same batch. Both get half the span, so the next tap on
  /// the hole asks a narrower slice.
  @Test func aCutSlicesHoleKeepsTheRowAboveTheLowerNeighbourAndHalvesTheSpan() {
    let hold = FakeHold()
    let (source, recorder) = start(gaps: [gap], hold: hold)
    source.gapEnds.spans[gap.lowerBound] = 14_400
    let hole: ClosedRange<Int64> = 1_001...9_999
    let above: ClosedRange<Int64> = 15_402...19_600
    let aboveID = HomeGap.rowID(lowerBound: above.lowerBound)
    source.loadGap(gapID, end: .older)
    #expect(recorder.loads.last?.end == .older(span: 14_400))
    let loaded = [Fix.event(bob, 15_000), Fix.event(bob, 12_000), Fix.event(bob, 10_000)]
    source.receive(loaded)
    recorder.tick(source)
    #expect(loaded.allSatisfy { source.index(of: HomeTimelineSource.rowID($0.id)) == nil })
    source.gapLoadEnded(gapID, failure: nil, gaps: [hole, above], cut: true)
    recorder.tick(source)

    let batch = recorder.batches.last
    #expect(batch?.removedIDs.isEmpty == true)
    #expect(Set(batch?.insertedIDs ?? []) == Set([aboveID] + loaded.map { HomeTimelineSource.rowID($0.id) }))
    #expect(batch?.end(of: gapID) == .older)
    let rows = source.rowIDs
    let index = rows.firstIndex(of: below)
    #expect(
      index.map { Array(rows[($0 - 5)..<$0]) } == [aboveID] + loaded.map { HomeTimelineSource.rowID($0.id) } + [gapID])
    #expect(gapState(source, gapID) == HomeGap(range: hole, load: .idle))
    #expect(source.gapEnds.spans[gap.lowerBound] == 7_200)
    #expect(source.gapEnds.spans[above.lowerBound] == 7_200)
    source.loadGap(gapID, end: .older)
    #expect(recorder.loads.last?.range == hole)
    #expect(recorder.loads.last?.end == .older(span: 7_200))
  }

  /// A failed slice applies what it brought the same way, in one batch with the row's failed state; the span stays.
  @Test func aFailedSliceAppliesWhatItBroughtWithTheRowsReason() {
    let hold = FakeHold()
    let (source, recorder) = start(gaps: [gap], hold: hold)
    source.loadGap(gapID, end: .older)
    source.receive([Fix.event(bob, 3_000)])
    recorder.tick(source)
    #expect(source.index(of: post(bob, 3_000)) == nil)
    source.gapLoadEnded(gapID, failure: "A relay could not be reached", gaps: [gap])
    recorder.tick(source)
    let batch = recorder.batches.last
    #expect(batch?.insertedIDs == [post(bob, 3_000)])
    #expect(batch?.updatedIDs.contains(gapID) == true)
    #expect(batch?.end(of: gapID) == .older)
    #expect(gapState(source, gapID) == HomeGap(range: gap, load: .failed("A relay could not be reached")))
    #expect(source.index(of: post(bob, 3_000)).map { $0 + 1 } == source.index(of: gapID))
    #expect(source.gapEnds.spans[gap.lowerBound] == 3_600)
  }

  /// An older end that ends during a momentum does not end yet: the row stays loading and the posts parked, also those
  /// stored meanwhile; a top insert that arrives meanwhile is held too. When the momentum ends, one batch applies them
  /// all with the row's new state.
  @Test func anOlderEndThatEndsDuringAMomentumAppliesWithItsRowInOneBatchAfterIt() {
    let hold = FakeHold()
    let (source, recorder) = start(gaps: [gap], hold: hold)
    let remaining: ClosedRange<Int64> = 4_602...19_600
    let remainingID = HomeGap.rowID(lowerBound: remaining.lowerBound)
    source.loadGap(gapID, end: .older)
    source.receive([Fix.event(bob, 4_000)])
    recorder.tick(source)
    hold.decelerating = true
    recorder.tick(source)
    let before = recorder.batches.count
    source.gapLoadEnded(gapID, failure: nil, gaps: [remaining])
    source.receive([Fix.event(bob, 2_000), Fix.event(bob, 30_000)])
    recorder.tick(source)
    recorder.tick(source)
    #expect(recorder.batches.count == before, "a batch applied during the momentum")
    #expect(gapState(source, gapID)?.load == .loading)
    #expect(source.gapEnds.loads[gap.lowerBound]?.parked.count == 2)
    source.loadGap(gapID, end: .older)
    #expect(recorder.loads.count == 1, "a row whose load waits to end loaded again")

    hold.decelerating = false
    recorder.tick(source)

    #expect(recorder.batches.count == before + 1)
    let batch = recorder.batches.last
    #expect(batch?.removedIDs == [gapID])
    #expect(
      Set(batch?.insertedIDs ?? [])
        == Set([remainingID, post(bob, 4_000), post(bob, 2_000), post(bob, 30_000)]))
    #expect(batch?.end(of: gapID) == .older)
    #expect(source.gapEnds.loads.isEmpty)
    #expect(source.loadingGaps.isEmpty)
  }

  /// A rebuild takes over the running older end and the rows' spans: a post stored before the rebuild is in the rebuilt
  /// list's first page once, one stored after it is parked there and applies once with the load's end.
  @Test func aRebuildTakesOverTheOlderEndAndItsSpanWithoutDoublingAPost() {
    let hold = FakeHold()
    let (shown, _) = start(gaps: [gap], hold: hold)
    shown.gapEnds.spans[gap.lowerBound] = 7_200
    shown.loadGap(gapID, end: .older)
    let early = Fix.event(bob, 4_000)
    shown.receive([early])
    let recorder = OlderEndRecorder()
    recorder.tick(shown)
    let rebuilt = HomeTimelineSource(authors: [alice, bob])
    _ = TimelineOrderWatch(rebuilt)
    rebuilt.addApplyObserver { recorder.batches.append($0) }
    rebuilt.takeGapLoads(from: shown)
    rebuilt.showGaps([gap])
    rebuilt.start(Array(page[..<40]) + [early] + Array(page[40...]), cut: false)
    recorder.tick(rebuilt)
    let rebuiltHold = FakeHold()
    rebuiltHold.onScreen = true
    rebuilt.growthHold = rebuiltHold
    #expect(rebuilt.index(of: post(bob, 4_000)) != nil)
    #expect(rebuilt.gapEnds.loads[gap.lowerBound]?.slice == 1_001...8_201)
    #expect(rebuilt.gapEnds.loads[gap.lowerBound]?.parked.isEmpty == true)
    rebuilt.receive([Fix.event(bob, 3_000)])
    recorder.tick(rebuilt)
    #expect(rebuilt.index(of: post(bob, 3_000)) == nil)
    rebuilt.gapLoadEnded(gapID, failure: nil, gaps: [8_202...19_600])
    recorder.tick(rebuilt)
    let ids = rebuilt.rowIDs
    #expect(ids.filter { $0 == post(bob, 4_000) }.count == 1)
    #expect(ids.filter { $0 == post(bob, 3_000) }.count == 1)
    #expect(recorder.batches.last?.end(of: gapID) == .older)
    #expect(rebuilt.gapEnds.spans[8_202] == 14_400)
  }

}

// The span and the profile list.
extension HomeGapOlderEndTests {
  /// Each row keeps its own span: a load of one row changes no other row's.
  @Test func eachRowKeepsItsOwnSpan() {
    let hold = FakeHold()
    let second: ClosedRange<Int64> = 19_601...19_605
    let (source, recorder) = start(gaps: [gap, second], hold: hold)
    let secondID = HomeGap.rowID(lowerBound: second.lowerBound)
    source.loadGap(gapID, end: .older)
    source.gapLoadEnded(gapID, failure: nil, gaps: [4_602...19_600, second])
    recorder.tick(source)
    #expect(source.gapEnds.spans[4_602] == 7_200)
    source.loadGap(secondID, end: .older)
    #expect(recorder.loads.last?.id == secondID)
    #expect(recorder.loads.last?.end == .older(span: 3_600))
  }

  /// The span after a slice: doubled after few posts and no hole, up to a day; halved after a cut, down to an hour;
  /// kept after a failure or after a slice that brought many posts.
  @Test func theSpanDoublesHalvesAndStaysWithinAnHourAndADay() {
    var span = HomeOlderGapLoad.firstSpan
    var doubled: [Int64] = []
    for _ in 0..<6 {
      span = HomeOlderGapLoad.nextSpan(after: span, brought: 49, cut: false, failed: false)
      doubled.append(span)
    }
    #expect(doubled == [7_200, 14_400, 28_800, 57_600, 86_400, 86_400])
    #expect(HomeOlderGapLoad.nextSpan(after: 86_400, brought: 0, cut: true, failed: false) == 43_200)
    #expect(HomeOlderGapLoad.nextSpan(after: 3_600, brought: 0, cut: true, failed: false) == 3_600)
    #expect(HomeOlderGapLoad.nextSpan(after: 7_200, brought: 10, cut: false, failed: true) == 7_200)
    #expect(HomeOlderGapLoad.nextSpan(after: 7_200, brought: 50, cut: false, failed: false) == 7_200)
  }

  /// A profile list's gap row loads its newer end whatever end the list picked, and its posts apply as they come.
  @Test func aProfileGapRowLoadsItsNewerEndWhateverTheListPicked() {
    let source = HomeTimelineSource(profile: ProfileHeader(author: alice), tab: .replies)
    let recorder = OlderEndRecorder()
    source.addApplyObserver { recorder.batches.append($0) }
    source.gapLoadRequested = { id, range, end in recorder.loads.append(GapLoadRequest(id: id, range: range, end: end))
    }
    source.start([Fix.event(alice, 20_000), Fix.event(alice, 500)], cut: false)
    source.showGaps([gap])
    recorder.tick(source)
    let hold = FakeHold()
    hold.onScreen = true
    source.growthHold = hold
    #expect(!source.acceptsOlderEnd(for: gapID))
    source.loadGap(gapID, end: .older)
    #expect(recorder.loads.last?.end == .newer)
    source.receive([Fix.event(alice, 1_500)])
    recorder.tick(source)
    #expect(source.index(of: post(alice, 1_500)) != nil)
    #expect(recorder.batches.last?.filledGaps == [gapID])
    #expect(recorder.batches.last?.end(of: gapID) == .newer)
    #expect(source.gapEnds.loads.isEmpty)
  }
}

/// A gap load a source asked for.
private struct GapLoadRequest {
  let id: TimelineRowID
  let range: ClosedRange<Int64>
  let end: GapEnd
}

/// The batches a source applied and the gap loads it asked for.
@MainActor
private final class OlderEndRecorder {
  var batches: [TimelineApplyBatch] = []
  var loads: [GapLoadRequest] = []
  var time = 1_000.0

  func tick(_ source: HomeTimelineSource) {
    time += 1.0 / 60
    source.tick(now: time)
  }
}
