import HomeTimeline
import NostrKit
import NostrTestSupport
import SyncCore
import Testing

@testable import Astrenza
@testable import TimelineSources

/// A hashtag's list (docs/spec.md, "Search and hashtags"): the profile's model over a hashtag.
@MainActor @Suite(.hangCap)
struct HashtagListTests {
  let backend = FakeBackend()
  let alice = TestSigner(label: "hashtag-alice")

  private func note(_ second: Int64, _ tag: String?) -> Event {
    alice.sign(createdAt: second, kind: 1, tags: tag.map { [["t", $0]] } ?? [], content: "note \(second)")
  }

  /// The stored posts with the hashtag show first; the relays are asked for its posts by anyone, and for nobody's
  /// profile; a post without it that the store takes meanwhile is no row; older ones load at the end.
  @Test func theListHoldsThePostsWithTheHashtagAndAsksForMore() async throws {
    let store = RecordingStore([note(500, "walks"), note(400, "Walks"), note(450, "runs")])
    backend.timelineStore = store
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start()
    let sync = try #require(backend.lastSync)
    await sync.setAnswerStore(store)
    await sync.setCovered([450...10_000])
    await sync.setRelayPosts([note(600, "walks")])
    let model = ProfileTimelineModel(session: session, subject: .hashtag("walks"))
    let run = Task { await model.run() }
    defer { run.cancel() }
    await eventually { model.shown != nil && model.endsHandled >= 1 && !model.newestRunning }
    let list = try #require(model.shown)
    #expect(model.replies == nil)
    func shown() -> [Int64] {
      list.tick(now: 1)
      return list.rowIDs.compactMap { list.post($0)?.createdAt }
    }
    #expect(shown() == [600, 500])
    #expect(!list.opensAtNewest, "the list goes on following after its newest posts came")
    #expect(await sync.queries.map(\.spec) == [PostListSubject.hashtag("walks").spec()])

    await sync.store([note(700, nil), note(650, "walks")])
    list.showWaitingChanges()
    await eventually { shown().contains(650) }
    #expect(shown() == [650, 600, 500])

    await sync.setRelayPosts([note(300, "walks")])
    await sync.setCovered([200...10_000])
    list.readerComes()
    await eventually { shown().contains(300) }
    #expect(await sync.queries.last?.spec == PostListSubject.hashtag("walks").spec(until: 500))
  }
}
