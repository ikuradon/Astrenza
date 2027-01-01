import DebugTimelineWorld
import HomeTimeline
import NostrKit
import RelayCore
import Sync
import SyncCore
import Testing

@testable import Astrenza
@testable import TimelineSources

/// The search in one person's posts, on a screen of its own.
extension SearchModelTests {
  /// On this device and from relays alike only what that person wrote shows, and nobody is looked for by name. The words
  /// go to a relay they write to that searches, and a private key goes nowhere there either.
  @Test func aSearchInSomebodysPostsStaysThere() async throws {
    let writes = RelayURL("wss://writes.example.com")
    let own = [note(300, "walk home"), note(100, "a long walk")]
    let others = note(200, "walk with me", by: bob)
    let relays = alice.sign(createdAt: 1, kind: 10_002, tags: [["r", writes.string, "write"]], content: "")
    let run = try await running(
      own + [others, relays, profile("Walker", of: alice)],
      in: SearchedList(postsOf: alice.publicKey, named: "Walker"))
    defer { run.task.cancel() }
    let (model, sync) = (run.model, run.sync)
    #expect(model.list?.title == "Posts by Walker")
    // Until hers says that it searches, the one the Search tab asks.
    #expect(model.relays?.source == .readRelays)
    await sync.publish { $0.relays[writes, default: RelayDiagnostics()].searches = true }
    await eventually { model.relays?.source == .person }

    model.text = FixtureData.writerNsec
    #expect(model.text.isEmpty && model.keyRefused)
    model.text = "walk"
    await eventually { !model.isReading }
    #expect(model.source.stored == own.map(\.id))
    #expect(model.source.people.isEmpty)

    let found = note(50, "a walk found by her relay")
    await sync.setSearchFinds([[note(40, "another walk", by: bob), found]])
    model.submit()
    await eventually { if case .ended = model.asking { true } else { false } }
    #expect(model.source.found == [found.id])
    let asked = await sync.queries.map(\.spec)
    #expect(asked.map(\.relays) == [[writes]] && asked.map(\.authors) == [[alice.publicKey]])
    #expect(asked.map(\.search) == ["walk"] && model.kept == nil)
  }
}
