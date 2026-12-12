import HomeTimeline
import NostrKit
import ResolverCore
import SyncCore
import Testing
import TimelineSpikeKit

@testable import Astrenza

/// A profile list (decision 0002, "Profiles"): the header first and the end row last from the first tick, newer posts
/// as late inserts below the header (R11), the bio's "more" as a declared height change never applied during a
/// momentum, content-only header resolves, older pages above the end row naming it as the row they fill.
@MainActor @Suite(.hangCap)
struct ProfileSourceTests {
  typealias Fix = HomeFixtures
  let alice = Fix.key(1)
  let header = ProfileListState.headerRowID
  let end = HomeTimelineSource.gapRowID

  private func makeSource(
    _ page: [Event], tab: ProfileListTab = .replies, mutant: HomeTimelineMutant? = nil
  ) -> (HomeTimelineSource, ProfileRecorder) {
    let source = HomeTimelineSource(profile: ProfileHeader(author: alice), tab: tab, mutant: mutant)
    let recorder = ProfileRecorder()
    source.addApplyObserver { recorder.batches.append($0) }
    source.start(page, cut: false)
    recorder.tick(source)
    return (source, recorder)
  }

  private func ids(_ events: [Event]) -> [TimelineRowID] { events.map { HomeTimelineSource.rowID($0.id) } }

  @Test func theHeaderAndTheEndRowFrameThePostsFromTheFirstTick() {
    let page = [Fix.event(alice, 100), Fix.event(alice, 300)]
    let (source, recorder) = makeSource(page)
    #expect(source.rowIDs == [header] + ids([page[1], page[0]]) + [end])
    #expect(recorder.batches.count == 1)
    guard case .profileEnd(.loading) = source.row(end)?.content else {
      Issue.record("the end row shows loading until the first page ended")
      return
    }
    #expect(source.unreadCount == 0 && source.newPostsCount == 0)
  }

  @Test func anEmptyListShowsTheHeaderAndTheEndRow() {
    let (source, _) = makeSource([])
    #expect(source.rowIDs == [header, end])
  }

  /// Home's top insert would apply at once between the header and the first post and move the posts on screen.
  @Test func aNewerPostWaitsBelowTheHeaderWhileThatBoundaryIsOnScreen() {
    let shown = [Fix.event(alice, 200)]
    let (source, recorder) = makeSource(shown)
    let hold = FakeHold()
    hold.onScreen = true
    source.growthHold = hold
    let newer = Fix.event(alice, 300)
    source.receive([newer])
    recorder.tick(source)
    #expect(source.rowIDs == [header] + ids(shown) + [end])
    #expect(source.waitingLateCount == 1)
    #expect(source.changes.waitingLate.map(\.position) == [.below(header)])
    #expect(source.newPostsCount == 0 && source.unreadCount == 0, "a profile counts nothing new")
    hold.onScreen = false
    recorder.tick(source)
    #expect(source.rowIDs == [header] + ids([newer] + shown) + [end])
  }

  @Test func theTopInsertMutantAppliesANewerPostAtOnce() {
    let (source, recorder) = makeSource([Fix.event(alice, 200)], mutant: .profileTopInserts)
    let hold = FakeHold()
    hold.onScreen = true
    source.growthHold = hold
    source.receive([Fix.event(alice, 300)])
    recorder.tick(source)
    #expect(source.waitingLateCount == 0)
    #expect(source.rowIDs.count == 4)
  }

  @Test func theBioOpensAsADeclaredHeightChangeAfterTheMomentum() {
    let (source, recorder) = makeSource([Fix.event(alice, 100)])
    source.receive([Fix.event(alice, 50, kind: 0, content: #"{"about":"a bio"}"#)])
    recorder.tick(source)
    let hold = FakeHold()
    source.growthHold = hold
    hold.decelerating = true
    recorder.tick(source)
    source.setBioOpen(true)
    let before = recorder.batches.count
    recorder.tick(source)
    #expect(recorder.batches.count == before, "the bio opened during a momentum")
    hold.decelerating = false
    recorder.tick(source)
    let batch = recorder.batches.last
    #expect(batch?.heightChanges.keys.contains(header) == true)
    #expect(batch?.heightChanges[header] == .some(nil), "measured in the batch, not announced")
    guard case .profileHeader(let row) = source.row(header)?.content else {
      Issue.record("no header")
      return
    }
    #expect(row.openedBio?.text == "a bio")
    #expect(row.header.expanded)
  }

  /// An open bio keeps the text it opened with, so a newer profile cannot change the open header's height.
  @Test func anOpenBioKeepsItsTextWhenANewerProfileArrives() {
    let (source, recorder) = makeSource([])
    source.receive([Fix.event(alice, 50, kind: 0, content: #"{"about":"first"}"#)])
    source.setBioOpen(true)
    recorder.tick(source)
    source.receive([Fix.event(alice, 60, kind: 0, content: #"{"about":"second, much longer"}"#)])
    recorder.tick(source)
    let batch = recorder.batches.last
    #expect(batch?.updatedIDs.contains(header) == true)
    #expect(batch?.heightChanges.isEmpty == true, "a profile is a content-only resolve")
    guard case .profileHeader(let row) = source.row(header)?.content else {
      Issue.record("no header")
      return
    }
    #expect(row.openedBio?.text == "first")
    #expect(row.header.about == "second, much longer")
  }

  @Test func theBioMutantOpensWithoutDeclaringIt() {
    let (source, recorder) = makeSource([], mutant: .bioUndeclared)
    source.setBioOpen(true)
    recorder.tick(source)
    #expect(recorder.batches.last?.heightChanges.isEmpty == true)
  }

  @Test func headerResolvesAreContentOnly() {
    let (source, recorder) = makeSource([])
    source.receive([Fix.event(alice, 50, kind: 3, tags: [["p", Fix.key(2).hex]])])
    recorder.tick(source)
    #expect(recorder.batches.last?.updatedIDs == [header])
    #expect(recorder.batches.last?.heightChanges.isEmpty == true)
    guard case .profileHeader(let row) = source.row(header)?.content else {
      Issue.record("no header")
      return
    }
    #expect(row.header.followCount == 1)
  }

  /// When the end row is the anchor, the post above it stays and the older posts push the end row down.
  @Test func anOlderPageLandsAboveTheEndRowAndNamesIt() {
    let page = [Fix.event(alice, 300)]
    let (source, recorder) = makeSource(page)
    let older = [Fix.event(alice, 200), Fix.event(alice, 100)]
    source.receive(older)
    source.setEnd(.more)
    recorder.tick(source)
    #expect(source.rowIDs == [header] + ids(page + older) + [end])
    #expect(recorder.batches.last?.filledGaps == [end])
    guard case .profileEnd(.more) = source.row(end)?.content else {
      Issue.record("the end row did not change")
      return
    }
  }

  @Test func theEndRowLoadsOlderOnlyWhenTappable() {
    let (source, _) = makeSource([])
    var asked = 0
    source.profile?.actions = { if $0 == .loadOlder { asked += 1 } }
    source.loadGap(end)
    #expect(asked == 0, "loading")
    source.setEnd(.exhausted)
    source.loadGap(end)
    #expect(asked == 1)
  }

  @Test func thePostsTabLeavesRepliesOutAndTheHeaderShowsTheTab() {
    let root = Fix.event(alice, 100)
    let reply = Fix.event(alice, 200, tags: [["e", root.id.hex, "", "reply"]])
    let (posts, recorder) = makeSource([root, reply], tab: .posts)
    #expect(posts.rowIDs == [header] + ids([root]) + [end])
    posts.setTab(.replies)
    recorder.tick(posts)
    guard case .profileHeader(let row) = posts.row(header)?.content else {
      Issue.record("no header")
      return
    }
    #expect(row.tab == .replies)
  }

  @Test func theHeaderAsksForItsJobsWhenInTheWindow() {
    let (source, _) = makeSource([])
    let none = source.headerJobs(in: TimelineResolveWindow(visible: [], ahead: []))
    #expect(none.visible.isEmpty && none.ahead.isEmpty)
    let shown = source.headerJobs(in: TimelineResolveWindow(visible: [header], ahead: []))
    #expect(shown.visible == [.profile(alice)])
  }

  @Test func theBoundNeverRisesAndAPageWithoutOneShowsAll() {
    let relay = FakeSync.pageRelay
    let full = AuthorPages.Result(lowerBound: 500, asked: [relay], answered: [relay])
    #expect(ProfileBound.after(nil, full) == .down(to: 500))
    #expect(ProfileBound.after(.down(to: 400), full) == .down(to: 400))
    #expect(ProfileBound.after(.down(to: 400), AuthorPages.Result(asked: [relay], answered: [relay])) == .all)
    #expect(ProfileBound.after(.all, full) == .all)
    #expect(ProfileBound.down(to: 500).contains(500) && !ProfileBound.down(to: 500).contains(499))
  }

  /// A page that failed proved nothing: the bound stays, and the store's posts below it stay hidden.
  @Test func aFailedPageKeepsTheBound() {
    let relay = FakeSync.pageRelay
    for failed in [
      AuthorPages.Result(), AuthorPages.Result(asked: [relay]), AuthorPages.Result(asked: [relay], offline: true),
    ] {
      #expect(failed.failure != nil)
      #expect(ProfileBound.after(.down(to: 400), failed) == .down(to: 400))
      #expect(ProfileBound.after(.all, failed) == .all)
      #expect(ProfileBound.after(nil, failed) == .all, "a failed first page shows what the store holds")
    }
  }
}

@MainActor
final class ProfileRecorder {
  var batches: [TimelineApplyBatch] = []
  var time = 1_000.0

  func tick(_ source: HomeTimelineSource) {
    time += 1.0 / 60
    source.tick(now: time)
  }
}
