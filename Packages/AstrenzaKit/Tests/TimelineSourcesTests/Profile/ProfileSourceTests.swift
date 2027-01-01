import HomeTimeline
import NostrKit
import ResolverCore
import SyncCore
import Testing
import TimelineRows

@testable import TimelineSources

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
    guard case .end(.loading) = source.row(end)?.content else {
      Issue.record("the end row shows loading until the first page ended")
      return
    }
    #expect(source.unreadCount == 0)
  }

  /// The removed-anchor rule picks only a post as the row that takes the ruler: never a profile's header or end row, nor
  /// the gap row that closes a home window whose first page was cut.
  @Test func onlyPostsArePostsInTheRowsThatCloseAList() {
    let page = [Fix.event(alice, 100), Fix.event(alice, 300)]
    let (profile, _) = makeSource(page)
    #expect(profile.rowIDs.map { profile.row($0)?.content.isPost } == [false, true, true, false])
    let home = HomeTimelineSource(authors: [alice])
    home.start(page, cut: true)
    home.tick(now: 1)
    #expect(home.rowIDs.count == 3)
    #expect(home.rowIDs.map { home.row($0)?.content.isPost } == [true, true, false])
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
    #expect(source.unreadCount == 0, "a profile counts nothing unread")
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

  /// An open bio keeps the text and the names it opened with, so neither a newer profile nor the name of somebody it
  /// names can change the open header's height.
  @Test func anOpenBioKeepsItsTextWhenANewerProfileArrives() throws {
    let (source, recorder) = makeSource([])
    let first = "first, with \(try NostrURI.uri(for: .npub(Fix.key(2))))"
    source.receive([Fix.event(alice, 50, kind: 0, content: #"{"about":"\#(first)"}"#)])
    source.setBioOpen(true)
    recorder.tick(source)
    source.receive([Fix.event(Fix.key(2), 55, kind: 0, content: #"{"name":"bob"}"#)])
    recorder.tick(source)
    #expect(recorder.batches.last?.heightChanges.isEmpty == true)
    if case .profileHeader(let row) = source.row(header)?.content {
      #expect(row.header.bio.names == [Fix.key(2): "bob"] && row.openedBio?.names.isEmpty == true)
    }
    source.receive([Fix.event(alice, 60, kind: 0, content: #"{"about":"second, much longer"}"#)])
    recorder.tick(source)
    let batch = recorder.batches.last
    #expect(batch?.updatedIDs.contains(header) == true)
    #expect(batch?.heightChanges.isEmpty == true, "a profile is a content-only resolve")
    guard case .profileHeader(let row) = source.row(header)?.content else {
      Issue.record("no header")
      return
    }
    #expect(row.openedBio?.text == first)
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
    source.setEnd(.exhausted)
    recorder.tick(source)
    #expect(source.rowIDs == [header] + ids(page + older) + [end])
    #expect(recorder.batches.last?.filledGaps == [end])
    guard case .end(.exhausted) = source.row(end)?.content else {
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

  // MARK: Mutes

  /// On the profile of a muted person their posts stay, each one line until a tap shows it; the row's change of height is
  /// declared. On another's, a repost of a muted post is left out.
  @Test func mutedPostsCollapseOnTheirAuthorsProfileOnly() throws {
    let bob = Fix.key(2)
    let post = Fix.event(alice, 100)
    let repost = Fix.event(alice, 200, kind: 6, tags: [["e", Fix.event(bob, 50).id.hex], ["p", bob.hex]])
    func list(muting person: PublicKey) -> (HomeTimelineSource, ProfileRecorder) {
      let rules = MuteRules([MuteItem(kind: .person, value: person.hex)], account: nil, at: 0, version: 1)
      let source = HomeTimelineSource(
        profile: ProfileHeader(author: alice), tab: .replies, mutes: rules, host: .manual())
      let recorder = ProfileRecorder()
      source.addApplyObserver { recorder.batches.append($0) }
      let events = [post, repost]
      let context = [Fix.event(bob, 50)]
      source.start(events, context: context, cut: false, muted: rules.verdict(on: events + context))
      recorder.tick(source)
      return (source, recorder)
    }

    let (own, recorder) = list(muting: alice)
    let row = HomeTimelineSource.rowID(post.id)
    #expect(own.rowIDs == [header] + ids([repost, post]) + [end])
    #expect(own.post(row)?.mute == .collapsed)
    own.perform(.revealPost(post.id))
    recorder.tick(own)
    #expect(own.post(row)?.mute == .revealed)
    #expect(recorder.batches.last?.heightChanges.keys.contains(row) == true)

    let (other, _) = list(muting: bob)
    #expect(other.rowIDs == [header] + ids([post]) + [end])
  }

  @Test func theOlderPostsOfAPersonMutedOnTheirProfileAreOneLineEach() {
    let (source, recorder) = makeSource([Fix.event(alice, 200)])
    let rules = MuteRules([MuteItem(kind: .person, value: alice.hex)], account: nil, at: 0, version: 1)
    source.setMutes(rules)
    let older = Fix.event(alice, 100)
    source.receive([older], muted: rules.verdict(on: [older]))
    recorder.tick(source)
    #expect(source.post(HomeTimelineSource.rowID(older.id))?.mute == .collapsed)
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
