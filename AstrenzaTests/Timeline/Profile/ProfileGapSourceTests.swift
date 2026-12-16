import HomeTimeline
import NostrKit
import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// A profile list's gap rows and its empty list's first load (decision 0002, "Profiles"): a gap known when the list is
/// built applies with its first rows; one that appears later is a late insert (R11), held during a momentum, placed at
/// its hole's oldest end below the hole's stored posts, never in their place; a tap loads its range; a list with no post
/// takes the end row's load as its fill, at once, held only during a momentum.
@MainActor @Suite(.hangCap)
struct ProfileGapSourceTests {
  typealias Fix = HomeFixtures
  let alice = Fix.key(1)
  let header = ProfileListState.headerRowID
  let end = HomeTimelineSource.gapRowID
  let hold = FakeHold()

  private func makeSource(
    _ page: [Event], gaps: [ClosedRange<Int64>] = [], mutant: HomeTimelineMutant? = nil
  ) -> (HomeTimelineSource, ProfileRecorder) {
    let source = HomeTimelineSource(profile: ProfileHeader(author: alice), tab: .replies, mutant: mutant)
    let recorder = ProfileRecorder()
    source.addApplyObserver { recorder.batches.append($0) }
    source.start(page, cut: false)
    source.showGaps(gaps)
    recorder.tick(source)
    source.growthHold = hold
    return (source, recorder)
  }

  private func ids(_ events: [Event]) -> [TimelineRowID] { events.map { HomeTimelineSource.rowID($0.id) } }

  private func gap(_ range: ClosedRange<Int64>) -> TimelineRowID { HomeGap.rowID(lowerBound: range.lowerBound) }

  /// The hole (201...399) between covered stretches: its stored post (300) sits above its row, the post below it (150)
  /// below.
  @Test func aGapKnownWhenTheListIsBuiltAppliesWithItsFirstRows() {
    let page = [Fix.event(alice, 500), Fix.event(alice, 300), Fix.event(alice, 150)]
    let (source, recorder) = makeSource(page, gaps: [201...399])
    #expect(source.rowIDs == [header] + ids([page[0], page[1]]) + [gap(201...399)] + ids([page[2]]) + [end])
    #expect(recorder.batches.count == 1)
    #expect(source.waitingLateCount == 0)
  }

  /// A gap a later query proves: it waits while its position is on screen, and during a momentum, then applies.
  @Test func aLaterGapWaitsOnScreenAndDuringAMomentum() {
    let page = [Fix.event(alice, 500), Fix.event(alice, 300), Fix.event(alice, 150)]
    let (source, recorder) = makeSource(page)
    hold.onScreen = true
    source.showGaps([201...399])
    recorder.tick(source)
    #expect(!source.rowIDs.contains(gap(201...399)))
    #expect(source.changes.waitingLate.count == 1)
    hold.onScreen = false
    hold.decelerating = true
    recorder.tick(source)
    recorder.tick(source)
    #expect(!source.rowIDs.contains(gap(201...399)), "a gap row applied during a momentum")
    hold.decelerating = false
    recorder.tick(source)
    #expect(source.rowIDs == [header] + ids([page[0], page[1]]) + [gap(201...399)] + ids([page[2]]) + [end])
    #expect(recorder.batches.last?.removedIDs.isEmpty == true, "a gap row took a post's place")
  }

  /// Each gap row mutant breaks the rule above: on screen it applies at once (a top insert), or during a momentum,
  /// or it removes the hole's stored post.
  @Test(arguments: [HomeTimelineMutant.profileGapTopInsert, .profileGapIgnoresHold, .profileGapReplacesPosts])
  func aGapRowMutantBreaksItsRule(_ mutant: HomeTimelineMutant) {
    let page = [Fix.event(alice, 500), Fix.event(alice, 300), Fix.event(alice, 150)]
    let (source, recorder) = makeSource(page, mutant: mutant)
    hold.onScreen = mutant == .profileGapTopInsert
    hold.decelerating = mutant == .profileGapIgnoresHold
    recorder.tick(source)
    source.showGaps([201...399])
    recorder.tick(source)
    switch mutant {
    case .profileGapReplacesPosts:
      #expect(source.rowIDs.contains(gap(201...399)))
      #expect(!source.rowIDs.contains(ids([page[1]])[0]), "the mutant kept the hole's post")
    default:
      #expect(source.rowIDs.contains(gap(201...399)), "the mutant waited")
    }
  }

  /// A profile gap row's tap loads its range; what the load brings fills it, named in the batch, so when the gap row
  /// is the anchor the post above it stays; once the load ended and the hole is covered, the row leaves.
  @Test func aGapRowsTapLoadsItsRangeAndItsPostsFillIt() {
    let page = [Fix.event(alice, 500), Fix.event(alice, 150)]
    let (source, recorder) = makeSource(page, gaps: [201...399])
    var asked: [ClosedRange<Int64>] = []
    source.gapLoadRequested = { _, range in asked.append(range) }
    source.loadGap(gap(201...399))
    #expect(asked == [201...399])
    hold.onScreen = true
    let loaded = Fix.event(alice, 300)
    source.receive([loaded])
    recorder.tick(source)
    #expect(source.rowIDs == [header] + ids([page[0], loaded]) + [gap(201...399)] + ids([page[1]]) + [end])
    #expect(recorder.batches.last?.filledGaps == [gap(201...399)])
    source.gapLoadEnded(gap(201...399), failure: nil, gaps: [])
    recorder.tick(source)
    #expect(!source.rowIDs.contains(gap(201...399)))
  }

  /// The empty list's first load: every batch it brings applies at once below the header, newer ones too (R11 would
  /// hold them on screen in a list that cannot scroll), held only during a momentum, and names the end row as the row
  /// it fills. Once it ended, a newer post is a late insert again.
  @Test func anEmptyListTakesTheEndRowsLoadAsItsFill() {
    let (source, recorder) = makeSource([])
    source.beginEndFill()
    hold.onScreen = true
    let first = [Fix.event(alice, 200), Fix.event(alice, 100)]
    source.receive(first)
    recorder.tick(source)
    #expect(source.rowIDs == [header] + ids(first) + [end])
    #expect(recorder.batches.last?.filledGaps == [end])
    let newer = Fix.event(alice, 300)
    source.receive([newer])
    recorder.tick(source)
    #expect(source.waitingLateCount == 0, "the load's newer batch waited under R11")
    #expect(source.rowIDs == [header] + ids([newer] + first) + [end])

    hold.decelerating = true
    recorder.tick(source)
    let during = Fix.event(alice, 400)
    source.receive([during])
    recorder.tick(source)
    #expect(!source.rowIDs.contains(ids([during])[0]), "the load applied during a momentum")
    source.endFillEnded()
    hold.decelerating = false
    recorder.tick(source)
    #expect(source.rowIDs.first(where: { $0 != header }) == ids([during])[0])

    let after = Fix.event(alice, 500)
    source.receive([after])
    recorder.tick(source)
    #expect(source.waitingLateCount == 1, "a newer post after the load is a late insert")
  }

  /// A list that does not tick (a hidden tab) when the load ends: the posts received before the end apply as its fill,
  /// the ones received after it wait under R11, however late the next tick comes.
  @Test func aHiddenListsFillEndsWithItsLoad() {
    let (source, recorder) = makeSource([])
    source.beginEndFill()
    hold.onScreen = true
    let during = [Fix.event(alice, 200), Fix.event(alice, 100)]
    source.receive(during)
    source.endFillEnded()
    let after = Fix.event(alice, 300)
    source.receive([after])
    recorder.tick(source)
    #expect(source.rowIDs == [header] + ids(during) + [end])
    #expect(source.waitingLateCount == 1, "a post received after the load ended took its fill")
  }

  /// A list that shows posts takes no fill: its newer posts stay late inserts.
  @Test func aListWithPostsTakesNoFill() {
    let shown = [Fix.event(alice, 200)]
    let (source, recorder) = makeSource(shown)
    source.beginEndFill()
    hold.onScreen = true
    source.receive([Fix.event(alice, 300)])
    recorder.tick(source)
    #expect(source.waitingLateCount == 1)
  }

  /// The mutant: the empty list's later batches wait under R11.
  @Test func theEmptyLoadMutantWaitsUnderR11() {
    let (source, recorder) = makeSource([], mutant: .profileEmptyLoadLate)
    source.beginEndFill()
    hold.onScreen = true
    source.receive([Fix.event(alice, 200)])
    recorder.tick(source)
    source.receive([Fix.event(alice, 300)])
    recorder.tick(source)
    #expect(source.waitingLateCount == 1)
  }

  /// The end row's states are content-only: no height change is declared and none is drawn (the mutant grows it).
  @Test(arguments: [nil, HomeTimelineMutant.profileEndGrows])
  func theEndRowsStatesChangeNoHeight(_ mutant: HomeTimelineMutant?) {
    let (source, recorder) = makeSource([], mutant: mutant)
    for state in [ProfileEnd.more, .failed("No connection"), .exhausted, .loading] {
      source.setEnd(state)
      recorder.tick(source)
      #expect(recorder.batches.last?.updatedIDs == [end])
      #expect(recorder.batches.last?.heightChanges.isEmpty == true)
    }
    let grown = source.row(end)?.state.extraHeight ?? 0
    #expect(mutant == nil ? grown == 0 : grown > 0)
  }
}
