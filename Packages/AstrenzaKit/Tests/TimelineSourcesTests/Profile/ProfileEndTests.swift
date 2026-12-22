import HomeTimeline
import NostrKit
import Testing
import TimelineRows

@testable import TimelineSources

/// A profile list's end (decision 0002, "Profiles"): older posts load by themselves as the reader comes near the last
/// row, and the posts of a stretch that may be missing as the reader comes near it, with no row that marks it; a list
/// with no post takes the end row's load as its fill, at once, held only during a momentum.
@MainActor @Suite(.hangCap)
struct ProfileEndTests {
  typealias Fix = HomeFixtures
  let alice = Fix.key(1)
  let header = ProfileListState.headerRowID
  let end = HomeTimelineSource.gapRowID
  let hold = FakeHold()

  private func makeSource(
    _ page: [Event], mutant: HomeTimelineMutant? = nil
  ) -> (HomeTimelineSource, ProfileRecorder) {
    let source = HomeTimelineSource(profile: ProfileHeader(author: alice), tab: .replies, mutant: mutant)
    let recorder = ProfileRecorder()
    source.addApplyObserver { recorder.batches.append($0) }
    source.start(page, cut: false)
    recorder.tick(source)
    source.growthHold = hold
    return (source, recorder)
  }

  private func ids(_ events: [Event]) -> [TimelineRowID] { events.map { HomeTimelineSource.rowID($0.id) } }

  /// The older pages and holes the list asked its model for.
  private func asked(_ source: HomeTimelineSource) -> Asked {
    let asked = Asked()
    source.profile?.actions = { asked.actions.append($0) }
    return asked
  }

  private final class Asked {
    var actions: [ProfileListAction] = []
    var older: Int { actions.filter { $0 == .loadOlder }.count }
  }

  @Test func olderPostsLoadByThemselvesNearTheEnd() {
    let (source, recorder) = makeSource([Fix.event(alice, 300)])
    let asked = asked(source)
    source.setEnd(.more)
    hold.distance = 2.5
    recorder.tick(source)
    #expect(asked.older == 0, "the reader is far from the end")
    hold.distance = 2
    recorder.tick(source)
    recorder.tick(source)
    #expect(asked.older == 1, "one page at a time")
    source.receive([Fix.event(alice, 200)])
    source.setEnd(.more)
    recorder.tick(source)
    #expect(asked.older == 2)
    source.setEnd(.exhausted)
    recorder.tick(source)
    #expect(asked.older == 2, "nothing older is left")
  }

  /// An author who only replies, on "Posts": the pages bring nothing the list shows, and it stops until a tap.
  @Test func pagesThatBringNoRowStopLoadingByThemselves() {
    let (source, recorder) = makeSource([Fix.event(alice, 300)])
    let asked = asked(source)
    hold.distance = 0
    for _ in 0..<(ProfileListState.fruitlessPages + 3) {
      source.setEnd(.more)
      recorder.tick(source)
    }
    recorder.tick(source)
    #expect(asked.older == ProfileListState.fruitlessPages)
    guard case .end(.more) = source.row(end)?.content else {
      Issue.record("the end row does not ask for a tap")
      return
    }
    source.loadGap(end)
    #expect(asked.older == ProfileListState.fruitlessPages + 1)
  }

  /// Posts missing between two shown stretches are asked for once as the reader comes near, and again after a pull; no
  /// row marks them.
  @Test func aStretchThatMayMissPostsLoadsAsTheReaderComesNear() {
    let page = [Fix.event(alice, 500), Fix.event(alice, 150)]
    let (source, recorder) = makeSource(page)
    let asked = asked(source)
    source.setHoles([201...399])
    hold.distance = 5
    recorder.tick(source)
    #expect(asked.actions.isEmpty)
    hold.distance = 1
    recorder.tick(source)
    recorder.tick(source)
    #expect(asked.actions == [.loadHole(201...399)])
    #expect(source.rowIDs == [header] + ids(page) + [end])
    source.setHoles([201...399], again: true)
    recorder.tick(source)
    #expect(asked.actions == [.loadHole(201...399), .loadHole(201...399)])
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
    for state in [TimelineEnd.failed("No connection"), .exhausted, .loading] {
      source.setEnd(state)
      recorder.tick(source)
      #expect(recorder.batches.last?.updatedIDs == [end])
      #expect(recorder.batches.last?.heightChanges.isEmpty == true)
    }
    let grown = source.row(end)?.state.extraHeight ?? 0
    #expect(mutant == nil ? grown == 0 : grown > 0)
  }
}
