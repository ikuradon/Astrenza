import Foundation
import HomeTimeline
import NostrKit
import NostrTestSupport
import SyncCore
import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// A profile's lists on the session's sync (decision 0002, "Profiles"): the stored posts at once down to the shown
/// floor, batches above it, older posts from the end row, the retries of a failed newest query, the bio's state on
/// both lists, the store read off the main actor.
@MainActor @Suite(.hangCap)
struct ProfileTimelineModelTests {
  let backend = FakeBackend()
  let alice = TestSigner(label: "profile-model-alice")
  let header = ProfileListState.headerRowID
  let end = HomeTimelineSource.gapRowID

  func note(_ second: Int64, tags: [NostrKit.Tag] = []) -> Event {
    alice.sign(createdAt: second, kind: 1, tags: tags, content: "note \(second)")
  }

  func session(_ store: RecordingStore) async throws -> (AccountSession, FakeSync) {
    backend.timelineStore = store
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start()
    let sync = try #require(backend.lastSync)
    await sync.setAnswerStore(store)
    return (session, sync)
  }

  /// Runs the model until both lists exist and the newest posts query's end was handled.
  func running(_ model: ProfileTimelineModel, ends: Int = 1) async -> Task<Void, Never> {
    let task = Task { await model.run() }
    await eventually { model.replies != nil && model.endsHandled >= ends && !model.newestRunning }
    return task
  }

  func shownPosts(_ source: HomeTimelineSource?) -> [Int64] {
    source?.tick(now: 1)
    return (source?.rowIDs ?? []).compactMap { source?.post($0)?.createdAt }
  }

  func end(_ source: HomeTimelineSource?) -> ProfileEnd? {
    guard case .profileEnd(let end) = source?.row(end)?.content else { return nil }
    return end
  }

  /// Ended with no relay answering: nothing claimed.
  static let unanswered = QueryEnd.partial([.stopped(FakeSync.pageRelay, .timeLimit)])

  @Test func theStoredPostsShowAtOnceDownToTheShownFloor() async throws {
    let store = RecordingStore((1...6).map { note(Int64($0) * 100) })
    let (session, sync) = try await session(store)
    await sync.setCovered([300...10_000])
    let model = ProfileTimelineModel(session: session, author: alice.publicKey)
    let task = await running(model)
    defer { task.cancel() }
    #expect(await sync.queries.allSatisfy { !$0.readsLocal })
    #expect(
      await sync.queries.map(\.spec) == [
        ProfileTimelineModel.postsSpec(alice.publicKey), ProfileTimelineModel.listsSpec(alice.publicKey),
      ])
    #expect(model.coverage.floor == 300)
    #expect(shownPosts(model.shown) == [600, 500, 400, 300])
    #expect(model.shown?.rowIDs.first == header && model.shown?.rowIDs.last == end)
    #expect(end(model.shown) == .more)
    #expect(store.reads.allSatisfy { !$0.onMain }, "a store read ran on the main thread")

    // A batch the store inserts shows at or above the floor only.
    let newer = note(700)
    let below = note(50)
    store.add([newer, below])
    await sync.store([newer, below])
    await eventually { model.replies?.materializer.post(newer.id) != nil }
    #expect(model.replies?.materializer.post(below.id) == nil, "a post below the floor showed")
  }

  /// The header reads the author's stored profile first; the rows get it with the first read.
  @Test func theRowsShowTheAuthorsStoredProfile() async throws {
    let profile = alice.sign(createdAt: 10, kind: 0, content: #"{"name":"Alice of the example"}"#)
    let (session, _) = try await session(RecordingStore([profile] + (1...3).map { note(Int64($0) * 100) }))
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

  /// The end row asks for the posts older than the oldest one shown; the coverage its end brings lowers the floor, and
  /// the stored posts it proves append.
  @Test func theEndRowAsksForOlderPostsAndTheFloorFalls() async throws {
    let (session, sync) = try await session(RecordingStore((1...6).map { note(Int64($0) * 100) }))
    await sync.setCovered([400...10_000])
    await sync.setPostAnswers([FakeSync.QueryAnswer(), FakeSync.QueryAnswer(coverage: [0...10_000])])
    let model = ProfileTimelineModel(session: session, author: alice.publicKey)
    let task = await running(model)
    defer { task.cancel() }
    let shown = try #require(model.shown)
    #expect(shownPosts(shown) == [600, 500, 400])
    shown.loadGap(end)
    await eventually { model.endsHandled == 2 && !model.olderRunning }
    #expect(await sync.postQueries.map(\.until) == [nil, 400])
    #expect(model.coverage.floor == 0)
    #expect(shownPosts(model.shown) == [600, 500, 400, 300, 200, 100])
    #expect(end(model.shown) == .exhausted)
  }

  @Test func aNewestQueryNoRelayAnsweredShowsItsReasonAndWhatTheStoreHolds() async throws {
    let (session, sync) = try await session(RecordingStore([note(100), note(200)]))
    await sync.setPostAnswers([FakeSync.QueryAnswer(end: Self.unanswered)])
    let model = ProfileTimelineModel(session: session, author: alice.publicKey)
    let task = await running(model)
    defer { task.cancel() }
    #expect(model.coverage.floor == nil)
    #expect(shownPosts(model.shown) == [200, 100])
    #expect(end(model.shown) == .failed("No relay answered"))
  }

  /// A failed newest query is asked again, by the end row's tap and once discovery finished, never skipped for older
  /// posts: newer posts come with the newest query only.
  @Test func afterAFailedNewestQueryTheRetryAsksTheNewestAgain() async throws {
    let (session, sync) = try await session(RecordingStore([note(100), note(200)]))
    let failed = FakeSync.QueryAnswer(end: Self.unanswered)
    await sync.setPostAnswers([failed, failed, failed, FakeSync.QueryAnswer(coverage: [150...10_000])])
    let model = ProfileTimelineModel(session: session, author: alice.publicKey)
    let task = await running(model)
    defer { task.cancel() }
    let shown = try #require(model.shown)
    shown.tick(now: 1)
    #expect(end(shown) == .failed("No relay answered"))
    shown.loadGap(end)
    await eventually { model.endsHandled == 2 && !model.newestRunning }
    #expect(await sync.postQueries.map(\.until) == [nil, nil])

    // Discovery finishing asks it once more; this time no relay answers either.
    await sync.finishDiscovery()
    await eventually { model.endsHandled == 3 && !model.newestRunning }
    #expect(await sync.postQueries.map(\.until) == [nil, nil, nil])
    #expect(!model.newestAnswered)

    // The network path coming back asks it again; a relay answers.
    await sync.publish { $0.paused = .networkPathDown }
    await sync.statesSettled()
    #expect(model.endsHandled == 3, "the path going away asked again")
    await sync.publish { $0.paused = nil }
    await eventually { model.endsHandled == 4 && !model.newestRunning }
    #expect(await sync.postQueries.map(\.until) == [nil, nil, nil, nil])
    #expect(model.newestAnswered)
    shown.tick(now: 2)
    #expect(end(shown) == .more)

    // Answered, the end row's tap asks the older posts, and discovery or the path ask nothing more.
    shown.loadGap(end)
    await eventually { model.endsHandled == 5 && !model.olderRunning }
    #expect(await sync.postQueries.map(\.until) == [nil, nil, nil, nil, 100])
    await sync.publish { $0.paused = .networkPathDown }
    await sync.publish { $0.paused = nil }
    await sync.statesSettled()
    #expect(model.endsHandled == 5)
  }

  /// An older query that failed shows nothing more: the posts below the floor stay hidden, and the end row says why.
  @Test func aFailedOlderQueryKeepsTheFloor() async throws {
    let (session, sync) = try await session(
      RecordingStore([note(50), note(100)] + (4...6).map { note(Int64($0) * 100) }))
    await sync.setCovered([400...10_000])
    await sync.setPostAnswers([FakeSync.QueryAnswer(), FakeSync.QueryAnswer(end: Self.unanswered)])
    let model = ProfileTimelineModel(session: session, author: alice.publicKey)
    let task = await running(model)
    defer { task.cancel() }
    #expect(shownPosts(model.shown) == [600, 500, 400])
    let shown = try #require(model.shown)
    shown.loadGap(end)
    await eventually { model.endsHandled == 2 && !model.olderRunning }
    #expect(await sync.postQueries.map(\.until) == [nil, 400])
    #expect(model.coverage.floor == 400)
    #expect(shownPosts(model.shown) == [600, 500, 400], "the posts below the floor showed")
    #expect(end(model.shown) == .failed("No relay answered"))
  }

  /// The profile reads context for the author's posts only: a home batch of other authors reads nothing.
  @Test func otherAuthorsBatchesReadNoContext() async throws {
    let bob = TestSigner(label: "profile-model-bob")
    let store = RecordingStore((1...3).map { note(Int64($0) * 100) })
    let (session, sync) = try await session(store)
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
    let (session, _) = try await session(
      RecordingStore([root, reply, alice.sign(createdAt: 10, kind: 0, content: #"{"about":"bio"}"#)]))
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

  /// The author quotes their own note from below the shown floor; a lookup stores it later. It fills the quote's card
  /// as context and never becomes a row below the floor.
  @Test func aQuotedNoteBelowTheFloorFillsTheCardAndIsNoPost() async throws {
    let old = note(50)
    let quote = note(400, tags: [["q", old.id.hex]])
    let store = RecordingStore([note(300), quote])
    let (session, sync) = try await session(store)
    await sync.setCovered([300...10_000])
    let model = ProfileTimelineModel(session: session, author: alice.publicKey)
    let task = await running(model)
    defer { task.cancel() }
    func card() -> HomeCardNote? { model.posts?.materializer.post(quote.id)?.card }
    await eventually { card() != nil }
    #expect(card()?.state == .loading)
    store.add([old])
    await sync.store([old])
    await eventually { card()?.note != nil }
    #expect(card()?.note?.text == "note 50")
    #expect(model.posts?.materializer.post(old.id) == nil, "the quoted note became a post below the floor")
    #expect(shownPosts(model.posts) == [400, 300])
  }

  /// A repost's note that was not stored comes in a later batch of the home sync: its author's stored kind 0 names the
  /// card, read with it, since the store never hands a stored kind 0 to the lists again.
  @Test func aRepostedNoteFromALaterBatchShowsItsAuthorsStoredName() async throws {
    let bob = TestSigner(label: "profile-model-bob")
    let target = bob.sign(createdAt: 50, kind: 1, content: "bob's note")
    let repost = alice.sign(createdAt: 200, kind: 6, tags: [["e", target.id.hex]], content: "")
    let store = RecordingStore([repost, bob.sign(createdAt: 10, kind: 0, content: #"{"name":"Bob of the example"}"#)])
    let (session, sync) = try await session(store)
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
}
