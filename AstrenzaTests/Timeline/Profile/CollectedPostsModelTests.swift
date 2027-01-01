import DebugTimelineWorld
import HomeTimeline
import NostrCrypto
import NostrKit
import SyncCore
import Testing

@testable import Astrenza
@testable import TimelineSources

/// The pages of the account's bookmarks and reactions on the session's fake sync.
@MainActor @Suite(.hangCap)
struct CollectedPostsModelTests {
  private let backend = FakeBackend()
  private let alice = TestSigner(label: "collected-model-alice")
  private let key = FixtureData.writerKey

  private func note(_ second: Int64) -> Event {
    alice.sign(createdAt: second, kind: 1, content: "note \(second)")
  }

  private func reaction(to post: Event, _ second: Int64) throws -> Event {
    try key.sign(EventDraft(kind: 7, content: "+", tags: [["e", post.id.hex]], createdAt: second))
  }

  private func open(_ collection: PostCollection, _ stored: [Event]) async throws -> (CollectedPostsModel, FakeSync) {
    let store = RecordingStore(stored)
    backend.timelineStore = store
    try backend.keys.save(key, for: key.publicKey)
    let session = try AccountSession(account: key.publicKey, backend: backend)
    await session.start()
    let sync = try #require(backend.lastSync)
    await sync.setAnswerStore(store)
    return (CollectedPostsModel(session: session, collection: collection), sync)
  }

  /// What the device has shows, what it lacks is asked for by its name, and comes in at its place.
  @Test func aBookmarkTheDeviceLacksIsLookedFor() async throws {
    let notes = [note(100), note(200), note(300)]
    let list = try key.sign(
      EventDraft(
        kind: 10_003, content: "", tags: (notes + [note(1)]).map { ["e", $0.id.hex] }, createdAt: 1_000))
    let (model, sync) = try await open(.bookmarks, [notes[0], notes[2], list])
    await sync.setHeldNotes([notes[1]])
    let run = Task { await model.run() }
    defer { run.cancel() }
    await eventually { model.end == .exhausted && model.source.notShown == 1 }
    #expect(model.source.posts == notes.reversed().map(\.id))
    let lookups = await sync.noteLookups
    #expect(Set(lookups.flatMap(\.ids)) == [.id(notes[1].id), .id(note(1).id)] && !lookups.contains(where: \.tapped))
  }

  /// The relays are asked page by page. What the device has from further down than they were asked waits for the next
  /// page: there may be others between.
  @Test func olderReactionsComePageByPage() async throws {
    let notes = (1...4).map { note($0 * 100) }
    let own = try notes.enumerated().map { try reaction(to: $1, Int64(1_000 * ($0 + 1))) }
    let (model, sync) = try await open(.reactions, notes + [own[3]])
    await sync.setOtherAnswers([
      .init(events: [own[2], own[0]], end: .partial([.cut(FakeSync.pageRelay, 3_000)])), .init(events: [own[1]]),
    ])
    let run = Task { await model.run() }
    defer { run.cancel() }
    // "More" may also show for a moment before the rows that came are listed.
    await eventually { model.end == .more && model.source.posts.count == 2 }
    #expect(model.source.posts == [notes[3].id, notes[2].id])
    model.loadOlder()
    await eventually { model.end == .exhausted }
    #expect(model.source.posts == notes.reversed().map(\.id))
    let asked = await sync.queries.map(\.spec).filter { $0.kinds == [7] }
    #expect(asked.map(\.until) == [nil, 3_000] && asked.allSatisfy { $0.authors == [key.publicKey] })
  }
}
