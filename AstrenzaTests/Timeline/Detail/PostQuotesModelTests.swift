import DebugTimelineWorld
import NostrKit
import SyncCore
import Testing

@testable import Astrenza
@testable import TimelineSources

/// The list of a post's quotes on the session's fake sync.
@MainActor @Suite(.hangCap)
struct PostQuotesModelTests {
  private let backend = FakeBackend()
  private let alice = TestSigner(label: "quotes-model-alice")
  private let bob = TestSigner(label: "quotes-model-bob")
  private var post: Event { alice.sign(createdAt: 100, kind: 1, content: "the post") }

  private func quote(_ second: Int64, isOld: Bool = false) -> Event {
    let tag: NostrKit.Tag = isOld ? ["e", post.id.hex, "", "mention"] : ["q", post.id.hex]
    return bob.sign(createdAt: second, kind: 1, tags: [tag], content: "quote \(second)")
  }

  private func model(_ stored: [Event]) async throws -> (PostQuotesModel, FakeSync) {
    let store = RecordingStore([post] + stored)
    backend.timelineStore = store
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start()
    let sync = try #require(backend.lastSync)
    await sync.setAnswerStore(store)
    return (PostQuotesModel(session: session, post: post.id), sync)
  }

  /// The stored quotes show while the relays are asked where the author of the post reads, by both tags a quote has.
  @Test func theStoredQuotesShowBeforeThoseOfTheRelays() async throws {
    let (model, sync) = try await model([quote(300)])
    let answer = bob.sign(createdAt: 500, kind: 1, tags: [["e", post.id.hex, "", "root"]], content: "an answer")
    await sync.setRelayPosts([quote(400), quote(200, isOld: true), answer])
    await sync.setHoldQueries(true)
    let run = Task { await model.run() }
    defer { run.cancel() }
    await eventually {
      let asked = await sync.queries.count { $0.spec.kinds == [1] }
      return model.source.quotes == [quote(300).id] && asked == 2
    }
    #expect(model.end == .loading)
    await sync.finishQueries()
    await eventually { model.end == .exhausted }
    #expect(model.source.quotes == [quote(400), quote(300), quote(200, isOld: true)].map(\.id))
    let asked = await sync.queries.map(\.spec).filter { $0.kinds == [1] }
    #expect(Set(asked.map(\.tags)) == [["q": [post.id.hex]], ["e": [post.id.hex]]])
    #expect(asked.allSatisfy { $0.recipients == [alice.publicKey] && $0.authors.isEmpty && !$0.recordsCoverage })
  }

  /// A relay with more is asked on from where it stopped; one that stayed silent is asked the same again.
  @Test func theRowUnderTheQuotesAsksForWhatIsMissing() async throws {
    let (model, sync) = try await model([])
    let silent = QueryPartialReason.stopped(FakeSync.pageRelay, .stalled(.unreachable))
    let cut = QueryPartialReason.cut(FakeSync.pageRelay, 250)
    await sync.setPostAnswers([
      .init(end: .partial([silent])), .init(events: [quote(300, isOld: true)], end: .partial([cut])),
      .init(events: [quote(200, isOld: true)]),
    ])
    let run = Task { await model.run() }
    defer { run.cancel() }
    await eventually { model.end == .failed(TimelineEnd.partlyReason) }
    model.loadOlder()
    await eventually { model.end == .more }
    model.loadOlder()
    await eventually { model.end == .exhausted }
    #expect(model.source.quotes == [quote(300, isOld: true), quote(200, isOld: true)].map(\.id))
    #expect(await sync.postQueries.map(\.until) == [nil, nil, 250])
    #expect(await sync.queries.count { $0.spec.tags["q"] != nil } == 2, "asked again by a tag that had no more")
  }

  /// Once the reader moved the list, a new quote waits for a pull.
  @Test func aPullListsWhatCameAbove() async throws {
    let (model, sync) = try await model([quote(300)])
    await sync.setAnswersPulls(true)
    await sync.setRelayPosts([])
    let run = Task { await model.run() }
    defer { run.cancel() }
    await eventually { model.end == .exhausted }
    model.moved()
    await sync.setRelayPosts([quote(400), quote(200)])
    model.loadOlder()
    await eventually { model.source.quotes == [quote(300), quote(200)].map(\.id) && model.end == .exhausted }
    await model.pull()
    #expect(model.source.quotes == [quote(400), quote(300), quote(200)].map(\.id))
    #expect(model.pulls.said == nil)
  }
}
