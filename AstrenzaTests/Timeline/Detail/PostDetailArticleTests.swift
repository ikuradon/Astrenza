import DebugTimelineWorld
import HomeTimeline
import NostrKit
import Testing

@testable import Astrenza
@testable import TimelineSources

/// The page of an article, which goes by the article's address.
@MainActor @Suite(.hangCap)
struct PostDetailArticleTests {
  let backend = FakeBackend()
  let alice = TestSigner(label: "article-page-alice")

  private func article(_ second: Int64, _ title: String) -> Event {
    alice.sign(
      createdAt: second, kind: PostKinds.article, tags: [["d", "apples"], ["title", title]], content: "Many words.")
  }

  /// The stored version shows at once. The author's relays are asked for a newer one, which takes its place.
  @Test func aNewerVersionTakesThePlaceOfTheOneStored() async throws {
    let (old, new) = (article(100, "The old title"), article(200, "The new title"))
    let address = try #require(old.articleAddress)
    backend.timelineStore = RecordingStore([old])
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start()
    let sync = try #require(backend.lastSync)
    await sync.setAnswerStore(try #require(backend.timelineStore as? RecordingStore))
    await sync.setRelayPosts([new])
    await sync.setHoldQueries(true)
    let model = PostDetailModel(session: session, post: .address(address))
    var title: String? { model.source.thread.flatMap { model.source.post($0.opened.id) }?.article?.title }
    let run = Task { await model.run() }
    defer { run.cancel() }
    await eventually { title == "The old title" }
    await eventually {
      await sync.queries.contains { $0.spec.kinds == [address.kind] && $0.spec.tags == ["d": ["apples"]] }
    }
    await sync.setHoldQueries(false)
    await sync.finishQueries()
    await eventually { title == "The new title" }
    #expect(await sync.queries.contains { $0.spec.kinds == [5] && $0.spec.tags == ["a": [address.description]] })
  }
}
