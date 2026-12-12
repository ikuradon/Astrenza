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
