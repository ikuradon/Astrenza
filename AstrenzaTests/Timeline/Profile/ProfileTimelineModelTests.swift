import Foundation
import HomeTimeline
import NostrKit
import NostrTestSupport
import SyncCore
import Testing
import TimelineSpikeKit

@testable import Astrenza

/// A profile's lists on the session's sync (decision 0002, "Profiles"): the first page fetched, then the stored posts
/// down to where it reached; batches within that bound; older pages from the end row; the bio's state on both lists;
/// the store read off the main actor.
@MainActor @Suite(.hangCap)
struct ProfileTimelineModelTests {
  let backend = FakeBackend()
  let alice = TestSigner(label: "profile-model-alice")
  let header = ProfileListState.headerRowID
  let end = HomeTimelineSource.gapRowID

  private func note(_ second: Int64, tags: [NostrKit.Tag] = []) -> Event {
    alice.sign(createdAt: second, kind: 1, tags: tags, content: "note \(second)")
  }

  private func session() async throws -> (AccountSession, FakeSync) {
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start()
    let sync = try #require(backend.lastSync)
    return (session, sync)
  }

  private func page(_ bound: Int64?, answered: Bool = true) -> (events: [Event], result: AuthorPages.Result) {
    let relay = FakeSync.pageRelay
    return ([], AuthorPages.Result(lowerBound: bound, asked: [relay], answered: answered ? [relay] : []))
  }

  /// Runs the model until both lists exist and the first page has ended.
  private func running(_ model: ProfileTimelineModel) async -> Task<Void, Never> {
    let task = Task { await model.run() }
    await eventually { model.bound != nil && !model.fetching }
    return task
  }

  private func shownPosts(_ source: HomeTimelineSource?) -> [Int64] {
    source?.tick(now: 1)
    return (source?.rowIDs ?? []).compactMap { source?.post($0)?.createdAt }
  }

  private func end(_ source: HomeTimelineSource?) -> ProfileEnd? {
    guard case .profileEnd(let end) = source?.row(end)?.content else { return nil }
    return end
  }

  @Test func theFirstPageShowsTheStoredPostsDownToItsBound() async throws {
    let store = RecordingStore((1...6).map { note(Int64($0) * 100) })
    backend.timelineStore = store
    let (session, sync) = try await session()
    await sync.setAuthorPages([page(300)])
    let model = ProfileTimelineModel(session: session, author: alice.publicKey)
    let task = await running(model)
    defer { task.cancel() }
    #expect(await sync.authorPageCalls.map(\.until) == [nil])
    #expect(shownPosts(model.shown) == [600, 500, 400, 300])
    #expect(model.shown?.rowIDs.first == header && model.shown?.rowIDs.last == end)
    #expect(end(model.shown) == .more)
    #expect(store.reads.allSatisfy { !$0.onMain }, "a store read ran on the main thread")

    // A batch the store inserts shows within the bound only.
    let newer = note(700)
    let below = note(50)
    store.add([newer, below])
    await sync.store([newer, below])
    await eventually { model.replies?.materializer.post(newer.id) != nil }
    #expect(model.replies?.materializer.post(below.id) == nil, "a post below the bound showed")
  }

  /// The header reads the author's stored profile first; the rows still get it with the first page.
  @Test func theRowsShowTheAuthorsStoredProfile() async throws {
    let profile = alice.sign(createdAt: 10, kind: 0, content: #"{"name":"Alice of the example"}"#)
    let store = RecordingStore([profile] + (1...3).map { note(Int64($0) * 100) })
    backend.timelineStore = store
    let (session, sync) = try await session()
    await sync.setAuthorPages([page(nil)])
    let model = ProfileTimelineModel(session: session, author: alice.publicKey)
    let task = await running(model)
    defer { task.cancel() }
    let shown = model.shown
    shown?.tick(now: 1)
    let posts = (shown?.rowIDs ?? []).compactMap { shown?.post($0) }
    #expect(posts.count == 3)
    #expect(posts.allSatisfy { $0.profile?.name == "Alice of the example" }, "a row shows the short key")
    guard case .profileHeader(let row) = shown?.row(header)?.content else {
      Issue.record("no header")
      return
    }
    #expect(row.header.profile?.name == "Alice of the example")
  }

  @Test func theEndRowFetchesTheNextOlderPage() async throws {
    let store = RecordingStore((1...6).map { note(Int64($0) * 100) })
    backend.timelineStore = store
    let (session, sync) = try await session()
    await sync.setAuthorPages([page(400), page(nil)])
    let model = ProfileTimelineModel(session: session, author: alice.publicKey)
    let task = await running(model)
    defer { task.cancel() }
    let shown = try #require(model.shown)
    shown.tick(now: 1)
    shown.loadGap(end)
    await eventually { await sync.authorPageCalls.count == 2 }
    await eventually { model.pagesFetched == 2 && !model.fetching }
    #expect(await sync.authorPageCalls.map(\.until) == [nil, 400])
    #expect(shownPosts(model.shown) == [600, 500, 400, 300, 200, 100])
    #expect(model.bound == .all)
    #expect(end(model.shown) == .more || end(model.shown) == .exhausted)
  }

  @Test func aPageNoRelayAnsweredShowsItsReasonAndWhatTheStoreHolds() async throws {
    backend.timelineStore = RecordingStore([note(100), note(200)])
    let (session, sync) = try await session()
    await sync.setAuthorPages([page(nil, answered: false)])
    let model = ProfileTimelineModel(session: session, author: alice.publicKey)
    let task = await running(model)
    defer { task.cancel() }
    #expect(shownPosts(model.shown) == [200, 100])
    #expect(end(model.shown) == .failed("No relay answered"))
  }

  /// A failed newest page is asked again, by the end row's tap and once discovery finished, never skipped for an
  /// older page: the author's newer posts and lists come with the newest page only.
  @Test func afterAFailedNewestPageTheRetryAsksTheNewestPageAgain() async throws {
    backend.timelineStore = RecordingStore([note(100), note(200)])
    let (session, sync) = try await session()
    await sync.setAuthorPages([
      page(nil, answered: false), page(nil, answered: false), page(nil, answered: false), page(nil),
    ])
    let model = ProfileTimelineModel(session: session, author: alice.publicKey)
    let task = await running(model)
    defer { task.cancel() }
    let shown = try #require(model.shown)
    shown.tick(now: 1)
    #expect(end(shown) == .failed("No relay answered"))
    shown.loadGap(end)
    await eventually { model.pagesFetched == 2 && !model.fetching }
    #expect(await sync.authorPageCalls.map(\.until) == [nil, nil])

    // Discovery finishing asks it once more; this time no relay answers either.
    await sync.finishDiscovery()
    await eventually { model.pagesFetched == 3 && !model.fetching }
    #expect(await sync.authorPageCalls.map(\.until) == [nil, nil, nil])
    #expect(!model.newestAnswered)

    // The network path coming back asks it again; a relay answers.
    await sync.publish { $0.paused = .networkPathDown }
    await sync.statesSettled()
    #expect(model.pagesFetched == 3, "the path going away asked a page")
    await sync.publish { $0.paused = nil }
    await eventually { model.pagesFetched == 4 && !model.fetching }
    #expect(await sync.authorPageCalls.map(\.until) == [nil, nil, nil, nil])
    #expect(model.newestAnswered)
    shown.tick(now: 2)
    #expect(end(shown) == .more || end(shown) == .exhausted)

    // Answered, the end row's tap asks the next older page, and discovery or the path change nothing more.
    shown.loadGap(end)
    await eventually { model.pagesFetched == 5 && !model.fetching }
    #expect(await sync.authorPageCalls.map(\.until) == [nil, nil, nil, nil, 100])
    await sync.publish { $0.paused = .networkPathDown }
    await sync.publish { $0.paused = nil }
    await sync.statesSettled()
    #expect(model.pagesFetched == 5)
  }

  /// An older page that failed shows nothing more: the posts below the bound stay hidden.
  @Test func aFailedOlderPageKeepsTheBound() async throws {
    backend.timelineStore = RecordingStore([note(50), note(100)] + (4...6).map { note(Int64($0) * 100) })
    let (session, sync) = try await session()
    await sync.setAuthorPages([page(400), page(nil, answered: false)])
    let model = ProfileTimelineModel(session: session, author: alice.publicKey)
    let task = await running(model)
    defer { task.cancel() }
    #expect(shownPosts(model.shown) == [600, 500, 400])
    let shown = try #require(model.shown)
    shown.loadGap(end)
    await eventually { model.pagesFetched == 2 && !model.fetching }
    #expect(await sync.authorPageCalls.map(\.until) == [nil, 400])
    #expect(model.bound == .down(to: 400))
    #expect(shownPosts(model.shown) == [600, 500, 400], "the posts below the bound showed")
    #expect(end(model.shown) == .failed("No relay answered"))
  }

  /// The profile reads context for the author's posts only: a home batch of other authors reads nothing.
  @Test func otherAuthorsBatchesReadNoContext() async throws {
    let bob = TestSigner(label: "profile-model-bob")
    let store = RecordingStore((1...3).map { note(Int64($0) * 100) })
    backend.timelineStore = store
    let (session, sync) = try await session()
    await sync.setAuthorPages([page(nil)])
    let model = ProfileTimelineModel(session: session, author: alice.publicKey)
    let task = await running(model)
    defer { task.cancel() }
    let readsBefore = store.reads.count
    let home =
      (1...5).map { bob.sign(createdAt: 400 + Int64($0), kind: 1, content: "home \($0)") }
      + [bob.sign(createdAt: 410, kind: 0, content: #"{"name":"Bob"}"#)]
    store.add(home)
    await sync.store(home)
    // The author's next post, after them, says when the batch before it was dealt with.
    let own = note(500)
    store.add([own])
    await sync.store([own])
    await eventually { model.replies?.materializer.post(own.id) != nil }
    let bobIDs = Set(home.map(\.id.hex))
    let named = store.reads.dropFirst(readsBefore).filter { read in
      (read.filter.authors ?? []).contains(bob.publicKey)
        || read.filter.tagValues.values.contains { !bobIDs.isDisjoint(with: $0) }
        || (read.filter.ids ?? []).contains { bobIDs.contains($0.hex) }
    }
    #expect(named.isEmpty, "the profile read the store for another author's batch: \(named.map(\.filter))")
  }

  @Test func thePostsTabLeavesRepliesOutAndBothListsTakeTheBio() async throws {
    let root = note(100)
    let reply = note(200, tags: [["e", root.id.hex, "", "reply"]])
    backend.timelineStore = RecordingStore([
      root, reply, alice.sign(createdAt: 10, kind: 0, content: #"{"about":"bio"}"#),
    ])
    let (session, sync) = try await session()
    await sync.setAuthorPages([page(nil)])
    let model = ProfileTimelineModel(session: session, author: alice.publicKey)
    let task = await running(model)
    defer { task.cancel() }
    #expect(model.tab == .posts)
    #expect(shownPosts(model.posts) == [100])
    #expect(shownPosts(model.replies) == [200, 100])
    model.shown?.perform(.expandBio(true))
    for list in [model.posts, model.replies] {
      list?.tick(now: 2)
      guard case .profileHeader(let row) = list?.row(header)?.content else {
        Issue.record("no header")
        continue
      }
      #expect(row.openedBio?.text == "bio")
    }
    model.shown?.perform(.showTab(.replies))
    #expect(model.tab == .replies)
    #expect(model.shown === model.replies)
  }
}

// MARK: Pages that end late or fail first, and reposts

extension ProfileTimelineModelTests {
  /// A repost's note that was not stored comes in a later batch of the home sync: its author's stored kind 0 names the
  /// card, read with it, since the store never hands a stored kind 0 to the lists again.
  @Test func aRepostedNoteFromALaterBatchShowsItsAuthorsStoredName() async throws {
    let bob = TestSigner(label: "profile-model-bob")
    let target = bob.sign(createdAt: 50, kind: 1, content: "bob's note")
    let repost = alice.sign(createdAt: 200, kind: 6, tags: [["e", target.id.hex]], content: "")
    let store = RecordingStore([repost, bob.sign(createdAt: 10, kind: 0, content: #"{"name":"Bob of the example"}"#)])
    backend.timelineStore = store
    let (session, sync) = try await session()
    await sync.setAuthorPages([page(nil)])
    let model = ProfileTimelineModel(session: session, author: alice.publicKey)
    let task = await running(model)
    defer { task.cancel() }
    func card() -> HomeRepostedNote? {
      guard case .repost(_, _, let note) = model.replies?.materializer.post(repost.id)?.body else { return nil }
      return note
    }
    await eventually { model.replies?.materializer.post(repost.id) != nil }
    #expect(card() == nil, "the note was shown before it was stored")
    store.add([target])
    await sync.store([target])
    await eventually { card() != nil }
    #expect(card()?.profile?.name == "Bob of the example")
  }

  /// The newest page that answers after its first try failed lands above the stored posts the list already shows: the
  /// next tap asks from where that page reached, not from the oldest post shown, so the range between is asked for and
  /// the end row never claims it.
  @Test func aNewestPageAfterAFailedOneLeavesNoHoleAboveTheStoredPosts() async throws {
    backend.timelineStore = RecordingStore([note(100), note(200)])
    let (session, sync) = try await session()
    let relay = FakeSync.pageRelay
    let reached = AuthorPages.Result(lowerBound: 900, asked: [relay], answered: [relay], posts: 50)
    await sync.setAuthorPages([page(nil, answered: false), ([note(950), note(900)], reached), page(nil)])
    let model = ProfileTimelineModel(session: session, author: alice.publicKey)
    let task = await running(model)
    defer { task.cancel() }
    let shown = try #require(model.shown)
    func held() -> [Int64] { model.replies?.materializer.order.map(\.createdAt) ?? [] }
    shown.tick(now: 1)
    #expect(end(shown) == .failed("No relay answered"))
    #expect(held() == [200, 100])

    shown.loadGap(end)
    await eventually { model.pagesFetched == 2 && !model.fetching && held().count == 4 }
    #expect(held() == [950, 900, 200, 100])
    shown.tick(now: 2)
    #expect(end(shown) == .more, "the end row claimed the range between the newest page and the stored posts")
    shown.loadGap(end)
    await eventually { model.pagesFetched == 3 && !model.fetching }
    #expect(await sync.authorPageCalls.map(\.until) == [nil, nil, 900])
  }

  /// A relay the grace cut short answers after the page ended for display: its post reaches the list, and the page's
  /// final claim (800, above the display's 500) is where the next tap starts, so the range its relay did not send yet
  /// is asked for; the bound and the rows shown stay.
  @Test func aRelayThatAnsweredAfterTheGraceMovesWhereTheNextPageStarts() async throws {
    backend.timelineStore = RecordingStore((5...10).map { note(Int64($0) * 100) })
    let (session, sync) = try await session()
    let relay = FakeSync.pageRelay
    var shownResult = AuthorPages.Result(lowerBound: 500, asked: [relay], answered: [relay], posts: 50)
    shownResult.rest = 1
    let final = AuthorPages.Result(lowerBound: 800, asked: [relay], answered: [relay], posts: 100)
    await sync.setAuthorPages([([], shownResult), page(nil)])
    await sync.setAuthorPageRests([1: ([note(850)], final)], hold: true)
    let model = ProfileTimelineModel(session: session, author: alice.publicKey)
    let task = await running(model)
    defer { task.cancel() }
    func held() -> [Int64] { model.replies?.materializer.order.map(\.createdAt) ?? [] }
    #expect(held() == [1000, 900, 800, 700, 600, 500])
    #expect(model.cursor == 500)

    await sync.finishAuthorPageRests()
    await eventually { model.cursor == 800 && held().count == 7 }
    #expect(held() == [1000, 900, 850, 800, 700, 600, 500])
    #expect(model.bound == .down(to: 500))
    let shown = try #require(model.shown)
    shown.tick(now: 1)
    #expect(end(shown) == .more)
    shown.loadGap(end)
    await eventually { model.pagesFetched == 2 && !model.fetching }
    #expect(await sync.authorPageCalls.map(\.until) == [nil, 800])
  }
}
