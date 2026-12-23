import DebugTimelineWorld
import HomeTimeline
import NostrCrypto
import NostrKit
import SwiftUI
import Testing
import ZapCore

@testable import Astrenza
@testable import TimelineSources

/// A post's detail on the session's fake sync: what is stored shows first, then what the relays are asked for.
@MainActor @Suite(.hangCap)
struct PostDetailModelTests {
  let backend = FakeBackend()
  let alice = TestSigner(label: "post-detail-alice")
  let bob = TestSigner(label: "post-detail-bob")

  private func session(_ store: RecordingStore) async throws -> (AccountSession, FakeSync) {
    backend.timelineStore = store
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start()
    let sync = try #require(backend.lastSync)
    await sync.setAnswerStore(store)
    return (session, sync)
  }

  private func reply(_ second: Int64, to parent: Event, root: Event) -> Event {
    bob.sign(
      createdAt: second, kind: 1, tags: [["e", root.id.hex, "", "root"], ["e", parent.id.hex, "", "reply"]],
      content: "reply \(second)")
  }

  /// The stored post shows while relays are asked. Its replies are asked for where its author reads, and the rest of the
  /// conversation; a parent no relay had keeps a place that says so.
  @Test func theRelaysAreAskedForTheRepliesAndTheParentsNotStored() async throws {
    let root = alice.sign(createdAt: 100, kind: 1, content: "the start")
    let opened = reply(200, to: root, root: root)
    let store = RecordingStore([opened])
    let (session, sync) = try await session(store)
    let answer = reply(300, to: opened, root: root)
    let nested = reply(400, to: answer, root: root)
    await sync.setRelayPosts([answer, nested])
    await sync.setHoldQueries(true)
    let model = PostDetailModel(session: session, post: opened.id)
    let run = Task { await model.run() }
    defer { run.cancel() }
    await eventually { model.source.post(opened.id) != nil && model.asking }
    #expect(model.source.thread?.replies.isEmpty == true)
    await sync.finishQueries()
    await eventually { model.source.thread?.replies.count == 2 && !model.asking }

    #expect(model.source.thread?.replies.map(\.id) == [answer.id, nested.id])
    #expect(model.source.thread?.parents == [PostThread.Entry(id: root.id, missing: .failed)])
    #expect(!model.unanswered)
    let asked = await sync.postQueries
    #expect(Set(asked.prefix(2).map(\.tags)) == [["e": [opened.id.hex]], ["e": [root.id.hex]]])
    #expect(asked.allSatisfy { $0.recipients == [bob.publicKey] && $0.authors.isEmpty })
    let lookups = await sync.noteLookups
    #expect(lookups.map(\.ids) == [[root.id]] && lookups.allSatisfy(\.tapped))
  }

  /// Only receipts that the server of the author's address signed count, for this post and each payment once.
  @Test func theZapsOfAPostAreAddedUpFromReceiptsThatCount() async throws {
    let post = alice.sign(createdAt: 100, kind: 1, content: "a zapped post")
    let other = alice.sign(createdAt: 101, kind: 1, content: "another one")
    let profile = alice.sign(createdAt: 99, kind: 0, content: #"{"name":"Alice","lud16":"alice@example.com"}"#)
    let receiver = ZapReceiver(
      alice.publicKey, address: try #require(LightningAddress("alice@example.com")),
      receiptKey: FixtureZapServers.key.publicKey)
    func receipt(_ satoshis: Int64, for post: Event, at time: Int64, by key: SecretKey) throws -> Event {
      try ZapReceipt.madeUp(
        satoshis: satoshis, for: post, to: receiver, at: time, sender: bob.accountKey.sign, provider: key.sign)
    }
    let own = FixtureZapServers.key
    let receipts = [
      try receipt(21, for: post, at: 200, by: own), try receipt(100, for: post, at: 201, by: own),
      try receipt(5_000, for: post, at: 202, by: bob.accountKey), try receipt(700, for: other, at: 203, by: own),
    ]
    let (session, sync) = try await session(RecordingStore([post, profile] + receipts))
    let model = PostDetailModel(session: session, post: post.id)
    let run = Task { await model.run() }
    defer { run.cancel() }
    await eventually { model.zaps != nil }
    #expect(model.zaps?.satoshis == 121 && model.zaps?.count == 2)
    await eventually { await sync.queries.contains { $0.spec.kinds == [ZapReceipt.kind] } }
    let asked = await sync.queries.map(\.spec).first { $0.kinds == [ZapReceipt.kind] }
    #expect(asked?.tags == ["e": [post.id.hex]] && asked?.recipients == [alice.publicKey])
  }

  /// Two people went on answering each other below a post in the middle of a conversation: the whole exchange shows,
  /// however long, and so do the posts above it.
  @Test func aLongExchangeBelowAReplyShowsToItsEnd() async throws {
    var posts = [alice.sign(createdAt: 100, kind: 1, content: "the start")]
    for second in 1...12 { posts.append(reply(100 + Int64(second), to: posts[second - 1], root: posts[0])) }
    let opened = posts[3]
    let (session, sync) = try await session(RecordingStore([posts[0], opened]))
    await sync.setRelayPosts(posts)
    let model = PostDetailModel(session: session, post: opened.id)
    let run = Task { await model.run() }
    defer { run.cancel() }
    await eventually { await !sync.postQueries.isEmpty && !model.asking }
    #expect(model.source.thread?.replies.map(\.id) == posts[4...].map(\.id))
    #expect(model.source.thread?.parents == posts[..<3].map { PostThread.Entry(id: $0.id) })
  }

  /// Four parents: the two nearest stay, the others are counted until the tap. Three all show.
  @Test func fourParentsCollapseAboveTheNearestTwo() async throws {
    var posts = [alice.sign(createdAt: 100, kind: 1, content: "the start")]
    for second in 1...4 { posts.append(reply(100 + Int64(second), to: posts[second - 1], root: posts[0])) }
    let (session, _) = try await session(RecordingStore(posts))
    func shown(_ post: Event) async -> PostDetailModel {
      let model = PostDetailModel(session: session, post: post.id)
      let run = Task { await model.run() }
      await eventually { model.source.thread != nil }
      run.cancel()
      return model
    }
    let three = await shown(posts[3])
    #expect(three.parents.collapsed == 0 && three.parents.shown.map(\.id) == posts[0...2].map(\.id))
    let four = await shown(posts[4])
    #expect(four.parents.collapsed == 2 && four.parents.shown.map(\.id) == posts[2...3].map(\.id))
    four.showsEarlier = true
    #expect(four.parents.collapsed == 0 && four.parents.shown.map(\.id) == posts[0...3].map(\.id))
  }

  /// The post opens at the top edge with its parents above it, and stays there while the relays bring more of them.
  @Test func thePostStaysAtTheTopEdgeWhileItsParentsArrive() async throws {
    let long = Array(repeating: "a long text", count: 40).joined(separator: " ")
    let root = alice.sign(createdAt: 100, kind: 1, content: long)
    let second = alice.sign(createdAt: 200, kind: 1, tags: [["e", root.id.hex, "", "root"]], content: long)
    let parent = reply(300, to: second, root: root)
    let opened = reply(400, to: parent, root: root)
    // No replies: the content is then the parents and one screen, not an estimate of rows no one saw.
    let store = RecordingStore([parent, opened])
    let (session, _) = try await session(store)
    let model = PostDetailModel(session: session, post: opened.id)
    let feed = PostThreadFeed(store: store)
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.rootViewController = UIHostingController(rootView: PostDetailView(model: model))
    window.isHidden = false
    defer { window.isHidden = true }
    model.source.take(try await feed.read(opened.id))
    /// The height above the top edge, once the post is at it: a screen of content, no more and no less, is below.
    func above() -> CGFloat? {
      window.layoutIfNeeded()
      guard let list = scrollView(in: window) else { return nil }
      let above = list.contentOffset.y + list.adjustedContentInset.top
      let screen = list.bounds.inset(by: list.adjustedContentInset).height
      return abs(list.contentSize.height - above - screen) < 1 ? above : nil
    }
    await eventually { above().map { $0 > 1 } == true }
    for late in [second, root] {
      let before = try #require(above())
      store.add([late])
      model.source.take(try await feed.read(opened.id))
      await eventually { above().map { $0 > before + 100 } == true }
    }
  }

  private func scrollView(in view: UIView) -> UIScrollView? {
    (view as? UIScrollView) ?? view.subviews.lazy.compactMap { scrollView(in: $0) }.first
  }

  /// A post opened from a list is pushed once however fast the taps come, keeps its model while a profile or another
  /// post is over it, and ends when it is popped.
  @Test func aPushedPostKeepsItsModelUntilItIsPopped() async throws {
    let first = alice.sign(createdAt: 100, kind: 1, content: "first")
    let second = alice.sign(createdAt: 200, kind: 1, content: "second")
    let (session, _) = try await session(RecordingStore([first, second]))
    let tabs = AccountTabsModel(session: session)
    func model(_ route: PushedRoute) -> PostDetailModel? {
      if case .post(let model) = tabs.screen(for: route) { return model }
      return nil
    }
    tabs.open(post: first.id, on: .home)
    tabs.open(post: first.id, on: .home)
    #expect(tabs.homePath.map(\.target) == [.post(first.id)])
    let route = try #require(tabs.homePath.first)
    let detail = try #require(model(route))
    tabs.open(alice.publicKey, on: .home)
    tabs.open(post: second.id, on: .home)
    #expect(tabs.homePath.count == 3 && tabs.profilePath.isEmpty)
    let over = try #require(tabs.homePath.last)
    tabs.homePath.removeLast(2)
    #expect(model(route) === detail && model(over) == nil)
  }
}
