import HomeTimeline
import NostrKit
import NostrTestSupport
import RelayCore
import SyncCore
import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// Somebody's posts around a moment on the session's sync (docs/spec.md, "Posts around a moment"): what is asked and
/// what is claimed of it. Which post the list opens at is `PostsAroundTests`'.
@MainActor @Suite(.hangCap)
struct PostsAroundModelTests {
  private static let day: Int64 = 86_400
  /// Of the moment, and of now, a good while later.
  private static let (moment, now) = (20 * day, 60 * day)
  private let backend = FakeBackend()
  private let alice = TestSigner(label: "around-model-alice")
  private let end = HomeTimelineSource.gapRowID

  private func note(_ second: Int64) -> Event { alice.sign(createdAt: second, kind: 1, content: "note \(second)") }

  /// A model whose relays hold `posts`, not running yet.
  private func model(
    stored: [Event] = [], relays posts: [Event]
  ) async throws -> (PostsAroundModel, FakeSync) {
    let store = RecordingStore(stored)
    backend.timelineStore = store
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start()
    let sync = try #require(backend.lastSync)
    await sync.setAnswerStore(store)
    await sync.setRelayPosts(posts)
    let model = PostsAroundModel(session: session, postsOf: alice.publicKey, named: "Alice", around: Self.moment)
    model.now = { Self.now }
    return (model, sync)
  }

  private func running(_ model: PostsAroundModel) async -> Task<Void, Never> {
    let task = Task { await model.run() }
    await eventually { model.source != nil && !model.isOpening }
    return task
  }

  private func shown(_ model: PostsAroundModel) -> [Int64] {
    model.source?.tick(now: 1)
    return (model.source?.rowIDs ?? []).compactMap { model.source?.post($0)?.createdAt }
  }

  private func end(_ model: PostsAroundModel) -> TimelineEnd? {
    guard case .end(let end) = model.source?.row(end)?.content else { return nil }
    return end
  }

  /// The reader comes near the first row, or near the end.
  private func readerComes(_ model: PostsAroundModel, near row: TimelineRowID?) async throws {
    let list = try #require(model.source)
    list.didRestore()
    list.tick(now: 1)
    list.readerComes(near: try #require(row ?? list.rowIDs.first))
    await eventually { model.newerLoad == nil && !model.loadsOlder }
  }

  /// A post the device has, far from the moment, is not taken for the nearest: the relays are asked around the moment
  /// first. The questions claim nothing, or the person's profile would end at the moment, and the posts newer than that
  /// wait for the reader.
  @Test func theRelaysAreAskedAroundTheMomentWithoutAClaim() async throws {
    let posts = [3, 19, 21, 40, 41].map { note($0 * Self.day) }
    let (model, sync) = try await model(stored: [posts[0], posts[4]], relays: posts)
    let task = await running(model)
    defer { task.cancel() }
    #expect(shown(model) == [21, 19, 3].map { $0 * Self.day })
    #expect(end(model) == .exhausted)
    let asked = await sync.postQueries
    #expect(!asked.isEmpty && asked.allSatisfy { !$0.recordsCoverage && $0.authors == [alice.publicKey] })
    #expect(asked.allSatisfy { ($0.until ?? .max) < 41 * Self.day }, "the newest posts were asked for as well")
  }

  /// What the relays covered for the profile or for Home is not asked for again.
  @Test func whatIsCoveredAlreadyIsNotAskedFor() async throws {
    let posts = [3, 19, 21, 59].map { note($0 * Self.day) }
    let (model, sync) = try await model(stored: posts, relays: [])
    await sync.setCovered([0...Self.now])
    let task = await running(model)
    defer { task.cancel() }
    #expect(shown(model) == [59, 21, 19, 3].map { $0 * Self.day })
    #expect(await sync.postQueries.isEmpty)
  }

  /// Towards today a stretch at a time, over the days somebody was silent, until the newest; a scroll brings each.
  @Test func theNewerPostsComeAsTheReaderGoesUp() async throws {
    let posts = [19, 21, 40, 41].map { note($0 * Self.day) }
    let (model, _) = try await model(relays: posts)
    let task = await running(model)
    defer { task.cancel() }
    #expect(shown(model) == [21, 19].map { $0 * Self.day })
    var tops: [Int64] = []
    while model.source?.profile?.newer == .more, tops.count < 20 {
      try await readerComes(model, near: nil)
      tops.append(try #require(shown(model).first))
    }
    #expect(shown(model) == [41, 40, 21, 19].map { $0 * Self.day })
    #expect(tops == tops.sorted() && tops.count < 6)
  }

  /// A relay that is silent leaves no hole: nothing newer shows, the list says nothing, and a pull asks again.
  @Test func aFailureAboveIsAskedForAgainByAPull() async throws {
    let posts = [19, 21, 22].map { note($0 * Self.day) }
    let (model, sync) = try await model(relays: posts)
    let task = await running(model)
    defer { task.cancel() }
    await sync.setRelayPosts(nil)
    await sync.setPostAnswers([FakeSync.QueryAnswer(end: ProfileTimelineModelTests.unanswered)])
    try await readerComes(model, near: nil)
    let before = shown(model)
    #expect(before == [21, 19].map { $0 * Self.day } && model.source?.profile?.newer == NewerPosts.none)
    #expect(end(model) == .exhausted)
    await sync.setRelayPosts(posts)
    let list = try #require(model.source)
    list.refresh()
    await eventually { !list.isRefreshing && model.newerLoad == nil }
    #expect(shown(model).first == 22 * Self.day)
  }

  /// A relay sends some of it and goes silent: what it sent shows, and only below that it is asked again. Taken for all
  /// there is, the rest would be missing for good.
  @Test func whatARelayDidNotSendAnyMoreIsAskedForAgain() async throws {
    let posts = [19, 18, 10].map { note($0 * Self.day) }
    let (model, sync) = try await model(relays: [])
    await sync.setRelayPosts(nil)
    // For the older posts, and for the newer ones, which are asked for beside them: of those nothing is left.
    let some = FakeSync.QueryAnswer(
      events: Array(posts.prefix(2)), end: .partial([.stopped(FakeSync.pageRelay, .stalled(.silent))]),
      begun: [FakeSync.pageRelay: 18 * Self.day])
    await sync.setPostAnswers([some, some])
    let task = await running(model)
    defer { task.cancel() }
    await eventually { model.newerLoad == nil && !model.loadsOlder }
    try #require(shown(model).first == 19 * Self.day && end(model) != .exhausted, "\(shown(model))")
    await sync.setRelayPosts(posts)
    try await readerComes(model, near: end)
    await eventually { shown(model).count == 3 }
    #expect(shown(model) == [19, 18, 10].map { $0 * Self.day })
    #expect(await sync.postQueries.contains { $0.until == 18 * Self.day })
  }

  /// When nobody answers, the list says so instead of showing nothing for good, and a tap looks again.
  @Test func aListWithoutAnAnswerSaysSo() async throws {
    let (model, sync) = try await model(relays: [])
    await sync.setRelayPosts(nil)
    await sync.setPostAnswers(
      Array(repeating: FakeSync.QueryAnswer(end: ProfileTimelineModelTests.unanswered), count: 2))
    let task = await running(model)
    defer { task.cancel() }
    #expect(shown(model).isEmpty && end(model) == .failed("No relay answered"))
    await sync.setRelayPosts([note(19 * Self.day)])
    model.source?.loadGap(end)
    await eventually { model.hasPost && !model.isOpening }
    #expect(shown(model) == [19 * Self.day])
  }

  /// Somebody met here for the first time: where they write is looked for before they are asked for.
  @Test func wherePeopleWriteIsLookedForFirst() async throws {
    let (model, sync) = try await model(relays: [note(19 * Self.day)])
    let task = await running(model)
    defer { task.cancel() }
    #expect(await sync.profileLookups.asked == [[alice.publicKey]])
  }
}
