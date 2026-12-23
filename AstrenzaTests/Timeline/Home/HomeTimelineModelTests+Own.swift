import DebugTimelineWorld
import NostrKit
import Testing

@testable import Astrenza
@testable import TimelineSources

/// The account's own posts in Home (spec "Home").
extension HomeTimelineModelTests {
  /// What the account writes while the reader is further down: its row goes in above, the pill stays away, and the
  /// position kept is the post being read.
  @Test func thePillLeavesTheAccountsOwnPostsOut() async throws {
    let me = TestSigner(label: "model-me")
    let page = [note(alice, 300), note(alice, 200), note(alice, 100)]
    backend.timelineStore = RecordingStore(page)
    let session = try AccountSession(account: me.publicKey, backend: backend)
    await session.start()
    let sync = try #require(backend.lastSync)
    await sync.setAuthors([alice.publicKey, me.publicKey])
    await sync.finishDiscovery(account: me.publicKey)
    await session.startHome()
    let model = HomeTimelineModel(session: session)
    let (task, started) = await running(model)
    defer { task.cancel() }
    let source = try #require(started)
    let reading = TimelineAnchor(rowID: HomeTimelineSource.rowID(page[1].id), offset: -20)
    source.readingAnchor = reading
    await eventually { await sync.storedSubscriberCount == 1 }
    let own = note(me, 400)
    await sync.store([own])
    await eventually {
      source.tick(now: 2)
      return source.rowIDs.first == HomeTimelineSource.rowID(own.id)
    }
    #expect(source.unreadCount == 0 && source.readingAnchor == reading)
    await sync.store([note(alice, 500)])
    await eventually {
      source.tick(now: 3)
      return source.unreadCount == 1
    }
  }
}
