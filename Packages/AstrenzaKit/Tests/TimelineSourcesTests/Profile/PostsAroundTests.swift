import HomeTimeline
import NostrKit
import NostrTestSupport
import StoreCore
import Testing
import TimelineRows

@testable import TimelineSources

/// Somebody's posts around a moment (docs/spec.md): the list begins in the middle and grows at both ends.
@MainActor @Suite(.hangCap)
struct PostsAroundTests {
  let author = TestSigner(label: "around-alice")
  var alice: PublicKey { author.publicKey }
  let end = HomeTimelineSource.gapRowID

  private func note(_ second: Int64) -> Event { author.sign(createdAt: second, kind: 1, content: "a post") }

  private func ids(_ events: [Event]) -> [TimelineRowID] { events.map { HomeTimelineSource.rowID($0.id) } }

  private struct Opened {
    let source: HomeTimelineSource
    let recorder: ProfileRecorder
    let isCutAbove: Bool
  }

  /// The list over `posts`, opened at `moment` with what of them is known, and its first tick.
  private func open(
    _ posts: [Event], at moment: Int64, knowing known: ClosedRange<Int64>, mutes: MuteRules = .none
  ) async throws -> Opened {
    let feed = ProfileFeed(store: ProfilePinTests.Store(posts), subject: .author(alice), mutes: mutes)
    let (page, isCutAbove) = try await feed.posts(around: moment, within: known)
    let source = HomeTimelineSource(postsOf: alice, mutes: mutes, host: .manual())
    let recorder = ProfileRecorder()
    source.addApplyObserver { recorder.batches.append($0) }
    source.start(page.events, context: page.context, cut: false, muted: page.muted)
    source.open(at: moment)
    recorder.tick(source)
    return Opened(source: source, recorder: recorder, isCutAbove: isCutAbove)
  }

  @Test func theListOpensAtThePostNearestToTheMoment() async throws {
    let repost = author.sign(
      createdAt: 300, kind: 6, tags: [["e", String(repeating: "b", count: 64)]], content: "")
    let posts = [note(500), note(310), repost, note(290), note(100)]
    let stranger = TestSigner(label: "around-bob").sign(createdAt: 300, kind: 1, content: "not hers")
    for (moment, nearest) in [(Int64(300), 2), (309, 1), (295, 3), (900, 0), (1, 4)] {
      let source = try await open(posts + [stranger], at: moment, knowing: 0...1_000).source
      #expect(source.rowIDs == ids(posts) + [end], "newer ones above, older ones below")
      #expect(source.pendingRestore == TimelineAnchor(rowID: ids(posts)[nearest], offset: 0))
    }
  }

  /// The store can hold posts of theirs from a visited profile or a quote, with others missing between: those wait.
  @Test func onlyWhatIsKnownToBeWholeShows() async throws {
    let posts = [500, 300, 200, 50].map(note)
    let list = try await open(posts, at: 300, knowing: 150...400)
    #expect(list.source.rowIDs == ids([posts[1], posts[2]]) + [end] && !list.isCutAbove)
  }

  @Test func theNewerPostsComePageByPageFromTheOnesShownUp() async throws {
    let posts = (1...230).reversed().map { note(Int64($0)) }
    let store = ProfilePinTests.Store(posts)
    let feed = ProfileFeed(store: store, subject: .author(alice))
    let (first, isCutAbove) = try await feed.posts(around: 10, within: 0...1_000)
    #expect(first.events.map(\.createdAt) == (1...110).reversed().map(Int64.init) && isCutAbove && !first.cut)
    let newest = try #require(first.events.first)
    let next = try await feed.posts(above: TimelineCursor(newest), until: nil)
    #expect(next.events.map(\.createdAt) == (111...210).reversed().map(Int64.init) && next.cut)
    let last = try await feed.posts(above: TimelineCursor(try #require(next.events.first)), until: 215)
    #expect(last.events.map(\.createdAt) == (211...215).reversed().map(Int64.init) && !last.cut)
  }

  /// Above the post being read they go in at once, compensated like Home's new posts, and nothing counts as new.
  @Test func newerPostsGoInAboveTheReader() async throws {
    let shown = [note(300), note(200)]
    let list = try await open(shown, at: 300, knowing: 0...400)
    let (source, recorder) = (list.source, list.recorder)
    let hold = FakeHold()
    hold.onScreen = true
    source.growthHold = hold
    source.didRestore()
    let newer = [note(500), note(450)]
    source.receive(newer)
    recorder.tick(source)
    #expect(source.rowIDs == ids(newer + shown) + [end])
    #expect(source.waitingLateCount == 0 && source.unreadCount == 0)
    // Not while the list glides.
    hold.decelerating = true
    recorder.tick(source)
    source.receive([note(600)])
    recorder.tick(source)
    #expect(source.rowIDs.count == 5)
    hold.decelerating = false
    recorder.tick(source)
    #expect(source.rowIDs.count == 6)
  }

  @Test func newerPostsAreAskedForOnceNearTheFirstRow() async throws {
    let list = try await open([note(300)], at: 300, knowing: 0...400)
    let (source, recorder) = (list.source, list.recorder)
    var asked: [ProfileListAction] = []
    source.profile?.actions = { if $0 == .loadNewer { asked.append($0) } }
    let hold = FakeHold()
    (source.growthHold, hold.distance) = (hold, -5)
    source.didRestore()
    recorder.tick(source)
    #expect(asked.isEmpty, "nobody said that there are any")
    source.setNewer(.more)
    recorder.tick(source)
    #expect(asked.isEmpty, "the first row is four screens above")
    hold.distance = -2.5
    recorder.tick(source)
    recorder.tick(source)
    #expect(asked == [.loadNewer], "once, until the model says that there are more")
    source.setNewer(.more)
    recorder.tick(source)
    #expect(asked.count == 2)
  }

  /// Whoever asks for them wants to see them: one line each, as on a muted person's profile.
  @Test func thePostsOfSomebodyMutedAreLines() async throws {
    let mutes = MuteRules([MuteItem(kind: .person, value: alice.hex)], account: nil, at: 0, version: 1)
    let source = try await open([note(300)], at: 300, knowing: 0...400, mutes: mutes).source
    guard case .post(let post) = source.rows.first?.content else {
      Issue.record("the post is left out")
      return
    }
    #expect(post.mute.isOneLine)
  }
}
