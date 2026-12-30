import DebugTimelineWorld
import HomeTimeline
import NostrCrypto
import NostrKit
import Store
import StoreCore
import Synchronization
import Testing

@testable import Astrenza
@testable import TimelineSources

/// Posts their authors gave an end (NIP-40; docs/spec.md, "Relays and data") in a conversation that is open while the
/// end passes, in the store of the app.
@MainActor @Suite(.hangCap)
struct PostDetailEndedTests {
  private let bob = TestSigner(label: "detail-ended-bob")

  private func post(_ second: Int64, to parent: Event? = nil, root: Event? = nil, ends: Bool = false) -> Event {
    var tags: [NostrKit.Tag] = ends ? [["expiration", "2000"]] : []
    if let root { tags.append(["e", root.id.hex, "", "root"]) }
    if let parent { tags.append(["e", parent.id.hex, "", "reply"]) }
    return bob.sign(createdAt: second, kind: 1, tags: tags, content: "post \(second)")
  }

  /// The start of the conversation, the opened post and one of its replies end. All stay with what hangs on them when
  /// another reply comes, and a pull takes them away, but for the post the page is of.
  @Test func whatEndsInAnOpenConversationStaysUntilAPull() async throws {
    let now = Mutex<Int64>(1_000)
    let store = try GRDBStore(now: { now.withLock(\.self) })
    let root = post(100, ends: true)
    let opened = post(200, to: root, root: root, ends: true)
    let ended = post(300, to: opened, root: root, ends: true)
    let under = post(310, to: ended, root: root)
    _ = try store.insert([root, opened, ended, under].compactMap(VerifiedEvent.init(verifying:)), from: nil)
    let backend = FakeBackend()
    backend.timelineStore = store
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start()
    let sync = try #require(backend.lastSync)
    await sync.setMessageStore(store)
    await sync.setRelayPosts([])
    let model = PostDetailModel(session: session, post: opened.id)
    let run = Task { await model.run() }
    defer { run.cancel() }
    await eventually { model.source.thread?.replies.count == 2 && !model.asking }

    now.withLock { $0 = 3_000 }
    let new = post(400, to: opened, root: root)
    await sync.store([new])
    await eventually { model.source.thread?.replies.contains { $0.id == new.id } == true }
    var thread = try #require(model.source.thread)
    #expect(thread.parents.map(\.id) == [root.id] && thread.opened.missing == nil)
    #expect(thread.replies.map(\.id) == [ended.id, under.id, new.id])
    #expect((thread.parents + thread.replies).allSatisfy { $0.missing == nil })

    model.rows.refresh()
    await eventually { !model.rows.isRefreshing }
    thread = try #require(model.source.thread)
    let shown = (thread.parents + [thread.opened] + thread.replies).filter { $0.missing == nil }.map(\.id)
    #expect(shown.contains(opened.id) && shown.contains(new.id))
    #expect(!shown.contains(root.id) && !shown.contains(ended.id))
  }
}
