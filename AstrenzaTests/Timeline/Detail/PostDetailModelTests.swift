import DebugTimelineWorld
import HomeTimeline
import NostrCrypto
import NostrKit
import SwiftUI
import SyncCore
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
    #expect(model.source.thread?.parents.map(\.id) == [root.id])
    #expect(model.source.thread?.parents.first?.missing == .failed)
    #expect(model.rows.status == .complete)
    let asked = await sync.postQueries
    #expect(Set(asked.prefix(2).map(\.tags)) == [["e": [opened.id.hex]], ["e": [root.id.hex]]])
    #expect(asked.allSatisfy { $0.recipients == [bob.publicKey] && $0.authors.isEmpty })
    let lookups = await sync.noteLookups
    #expect(lookups.map(\.ids) == [[.id(root.id)]] && lookups.allSatisfy(\.tapped))
  }

  /// The reactions come from where the replies do, in pages; the numbers are the least there are when relays have more. A
  /// read-only account sees them, and is told what is missing when it wants to react.
  @Test func theReactionsAreAskedForAndCounted() async throws {
    let opened = alice.sign(createdAt: 100, kind: 1, content: "a post")
    let store = RecordingStore([opened, reaction("+", 150)])
    let (session, sync) = try await session(store)
    await sync.setRelayPosts([])
    let cut = QueryPartialReason.cut(FakeSync.pageRelay, 100)
    // For the zaps, too, whichever is asked for first.
    let answer = FakeSync.QueryAnswer(events: [reaction("🎉", 200, to: opened)], end: .partial([cut]))
    await sync.setOtherAnswers([answer, answer])
    let model = PostDetailModel(session: session, post: opened.id)
    var shown: PostThreadReactions { model.source.reactions.shown(on: opened.id) }
    let run = Task { await model.run() }
    defer { run.cancel() }
    await eventually { shown.chips.count == 1 && shown.isCut }
    #expect(shown.chips.map(\.emoji.content) == ["🎉"])
    let asked = try #require(await sync.queries.map(\.spec).first { $0.kinds == PostReactions.kinds })
    #expect(asked.tags == ["e": [opened.id.hex]] && asked.recipients == [alice.publicKey] && asked.pages == 10)
    // Whether it was taken back.
    await eventually {
      await sync.queries.contains { $0.spec.kinds == [5] && $0.spec.tags["e"] == [answer.events[0].id.hex] }
    }

    model.rows.perform(.conversation(.showPeople(.reaction(shown.chips[0].emoji))))
    #expect(session.writer.reacting?.post == opened.id && session.writer.reacting?.source === model.source)
    session.writer.reacting = nil
    session.writer.sheetClosed()
    model.rows.perform(.conversation(.chooseReaction))
    #expect(session.writer.choosingEmoji == nil && session.writer.problem == .readOnly)
  }

  /// A quote no question of the conversation finds is asked for and counted.
  @Test func theQuotesOfAPostAreAskedForAndCounted() async throws {
    let opened = alice.sign(createdAt: 100, kind: 1, content: "a post")
    let (session, sync) = try await session(RecordingStore([opened]))
    await sync.setRelayPosts([bob.sign(createdAt: 200, kind: 1, tags: [["q", opened.id.hex]], content: "look")])
    let model = PostDetailModel(session: session, post: opened.id)
    let run = Task { await model.run() }
    defer { run.cancel() }
    await eventually { model.source.reactions.shown(on: opened.id).quotes == 1 }
    #expect(await sync.queries.contains { $0.spec.tags == ["q": [opened.id.hex]] && $0.spec.kinds == [1] })
  }

  /// A reaction to `post`, or to another one.
  private func reaction(_ content: String, _ second: Int64, to post: Event? = nil) -> Event {
    let other = alice.sign(createdAt: 1, kind: 1, content: "another post")
    return bob.sign(createdAt: second, kind: 7, tags: [["e", (post ?? other).id.hex]], content: content)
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
    #expect(model.source.thread?.parents.map(\.id) == posts[..<3].map(\.id))
    #expect(model.source.thread?.wanted.isEmpty == true)
  }

  /// The row under the replies says that a relay did not answer, and its tap asks again.
  @Test func aSilentRelayIsAskedAgainFromTheRowUnderTheReplies() async throws {
    let opened = alice.sign(createdAt: 100, kind: 1, content: "a post")
    let (session, sync) = try await session(RecordingStore([opened]))
    let silent = QueryPartialReason.stopped(FakeSync.pageRelay, .stalled(.unreachable))
    await sync.setPostAnswers([FakeSync.QueryAnswer(end: .partial([silent]))])
    let model = PostDetailModel(session: session, post: opened.id)
    let run = Task { await model.run() }
    defer { run.cancel() }
    await eventually { model.rows.status == .unanswered }
    let answer = reply(300, to: opened, root: opened)
    await sync.setRelayPosts([answer])
    model.rows.perform(.conversation(.askAgain))
    await eventually { model.rows.status == .complete }
    #expect(model.source.thread?.replies.map(\.id) == [answer.id])
  }

  /// The post opens at the top edge with its parents above it. While parents and replies arrive it stays there, and
  /// where the user put it once they moved the list.
  @Test func theOpenedPostDoesNotMoveWhileOthersArrive() async throws {
    let long = Array(repeating: "a long text", count: 40).joined(separator: " ")
    let root = alice.sign(createdAt: 100, kind: 1, content: long)
    let second = alice.sign(createdAt: 200, kind: 1, tags: [["e", root.id.hex, "", "root"]], content: long)
    let parent = reply(300, to: second, root: root)
    let opened = reply(400, to: parent, root: root)
    let store = RecordingStore([opened])
    let (session, _) = try await session(store)
    let model = PostDetailModel(session: session, post: opened.id)
    let feed = PostThreadFeed(store: store)
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.rootViewController = UIHostingController(rootView: PostDetailView(model: model))
    window.isHidden = false
    defer { window.isHidden = true }
    /// How far below the top edge the post is.
    func top() -> CGFloat? {
      guard let list = collection(in: window),
        let index = model.rows.rowIDs.firstIndex(of: HomeTimelineSource.rowID(opened.id)),
        let frame = list.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame
      else { return nil }
      return frame.minY - list.contentOffset.y - list.contentInset.top
    }
    func take(_ late: Event) async throws {
      store.add([late])
      model.source.take(try await feed.read(.id(opened.id)))
      await eventually { model.rows.row(HomeTimelineSource.rowID(late.id))?.shownPost != nil }
    }
    model.source.take(try await feed.read(.id(opened.id)))
    await eventually { top().map { abs($0) < 0.5 } == true }
    for late in [parent, second] {
      try await take(late)
      #expect(abs(try #require(top())) < 0.5, "the post left the top edge")
    }
    let list = try #require(collection(in: window))
    list.contentOffset.y -= 130
    #expect(abs(try #require(top()) - 130) < 0.5)
    for late in [root, reply(600, to: opened, root: root)] {
      try await take(late)
      #expect(abs(try #require(top()) - 130) < 0.5, "the post moved")
    }
  }

  /// The reactions under the opened post push only what is below them.
  @Test func theOpenedPostDoesNotMoveWhenItsReactionsArrive() async throws {
    let opened = alice.sign(createdAt: 100, kind: 1, content: "a post")
    let answer = reply(300, to: opened, root: opened)
    let store = RecordingStore([opened, answer])
    let (session, _) = try await session(store)
    let model = PostDetailModel(session: session, post: opened.id)
    let feed = PostThreadFeed(store: store)
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.rootViewController = UIHostingController(rootView: PostDetailView(model: model))
    window.isHidden = false
    defer { window.isHidden = true }
    func place(_ id: EventID) -> CGFloat? {
      guard let list = collection(in: window),
        let index = model.rows.rowIDs.firstIndex(of: HomeTimelineSource.rowID(id)),
        let frame = list.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame
      else { return nil }
      return frame.minY - list.contentOffset.y - list.contentInset.top
    }
    model.source.take(try await feed.read(.id(opened.id)))
    await eventually { place(opened.id).map { abs($0) < 0.5 } == true && place(answer.id) != nil }
    let before = try #require(place(answer.id))
    let emoji = ["🎉", "🔥", "👀", "🙏", "👏", "💯", "✨", "💜", "🤙", "😂", "😢", "😮"]
    store.add(emoji.map { reaction($0, 700, to: opened) })
    model.source.take(try await feed.readReactions(to: .id(opened.id)))
    await eventually { place(answer.id).map { $0 > before + 20 } == true }
    #expect(abs(try #require(place(opened.id))) < 0.5, "the reactions moved the post")
  }

  private func collection(in view: UIView) -> UICollectionView? {
    (view as? UICollectionView) ?? view.subviews.lazy.compactMap { collection(in: $0) }.first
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
    #expect(tabs.homePath.map(\.target) == [.post(.id(first.id))])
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

// MARK: - How many there are

extension PostDetailModelTests {
  /// Where a relay has more than the app fetches, it is asked how many there are, and the numbers never say that this is
  /// all. The button at the top is there from the first post on, and asks again.
  @Test func aRelayWithMoreSaysHowManyThereAre() async throws {
    let opened = alice.sign(createdAt: 100, kind: 1, content: "a post")
    let (session, sync) = try await session(RecordingStore([opened]))
    await sync.setRelayCounts([7: 900, 6: 30, 1: 500])
    let cut = QueryEnd.partial([.cut(FakeSync.pageRelay, 100)])
    // However often it is asked for the rest.
    await sync.setPostAnswers(
      Array(repeating: .init(events: [reply(300, to: opened, root: opened)], end: cut), count: 100))
    await sync.setOtherAnswers(Array(repeating: .init(events: [reaction("+", 200, to: opened)], end: cut), count: 4))
    let model = PostDetailModel(session: session, post: opened.id)
    var replies: PostThreadReplies? {
      model.rows.tick(now: 1)
      guard case .replies(let replies)? = model.rows.row(PostThreadRows.repliesID)?.threadRow else { return nil }
      return replies
    }
    let run = Task { await model.run() }
    defer { run.cancel() }
    await eventually { model.source.reactions.counted == PostCounts(reactions: 900, reposts: 30, replies: 500) }
    await eventually { !model.asking }
    let shown = model.source.reactions.shown(on: opened.id)
    #expect(shown.counted == 900 && shown.reposts == 30 && shown.isCut)
    #expect(replies?.count == 500 && replies?.isAtLeast == true)
  }
}

// MARK: - A pull

extension PostDetailModelTests {
  private func pull(_ model: PostDetailModel) async {
    model.rows.refresh()
    await eventually { !model.rows.isRefreshing }
  }

  /// A pull asks anew, also while relays are being asked, and ends with the first: what a silent one sends later shows too.
  @Test func aPullEndsWithoutTheRelayThatStaysSilent() async throws {
    let post = alice.sign(createdAt: 100, kind: 1, content: "the start")
    backend.waitsForNoOtherRelay()
    let (session, sync) = try await session(RecordingStore([post]))
    let answer = reply(200, to: post, root: post)
    await sync.setRelayPosts([answer])
    await sync.setHoldQueries(true)
    let model = PostDetailModel(session: session, post: post.id)
    let run = Task { await model.run() }
    defer { run.cancel() }
    await eventually { await !sync.postQueries.isEmpty }
    await sync.setAnswersPulls(true)
    await pull(model)
    #expect(model.rows.pulls?.said == .nothingNew && model.asking)
    await sync.finishQueries()
    await eventually { model.source.thread?.replies.map(\.id) == [answer.id] && !model.asking }
  }

  /// Once all answered, a pull that brought a reply says no more, and one that brought nothing says so.
  @Test func aPullSaysWhenItBroughtNothing() async throws {
    let post = alice.sign(createdAt: 100, kind: 1, content: "the start")
    let (session, sync) = try await session(RecordingStore([post]))
    await sync.setRelayPosts([])
    let model = PostDetailModel(session: session, post: post.id)
    let run = Task { await model.run() }
    defer { run.cancel() }
    await eventually { await !sync.postQueries.isEmpty && !model.asking }
    let answer = reply(200, to: post, root: post)
    await sync.setRelayPosts([answer])
    await pull(model)
    #expect(model.source.thread?.replies.map(\.id) == [answer.id] && model.rows.pulls?.said == nil)
    await pull(model)
    #expect(model.rows.pulls?.said == .nothingNew)
  }

  /// A pull that comes while it is asked where the people who replied read asks for that again: replies to them may lie
  /// only there.
  @Test func aPullAsksAgainWhereThePeopleWhoRepliedRead() async throws {
    let post = alice.sign(createdAt: 100, kind: 1, content: "the start")
    let (session, sync) = try await session(RecordingStore([post, reply(200, to: post, root: post)]))
    await sync.setRelayPosts([])
    await sync.setHoldListQueries(true)
    let model = PostDetailModel(session: session, post: post.id)
    let run = Task { await model.run() }
    defer { run.cancel() }
    func asked() async -> Int {
      await sync.queries.count { $0.spec.kinds == [RelayLists.relayListKind] && $0.spec.authors == [bob.publicKey] }
    }
    await eventually { await asked() == 1 }
    await sync.setHoldListQueries(false)
    await pull(model)
    await eventually { !model.asking }
    #expect(await asked() == 2)
    await sync.finishQueries()
  }

  /// While the store cannot be read, the page says that. A pull then asks nobody and does not say that nothing is new.
  @Test func aPullSaysNothingNewOnlyWhenTheStoreCanBeRead() async throws {
    let post = alice.sign(createdAt: 100, kind: 1, content: "the start")
    let store = RecordingStore([post])
    let (session, sync) = try await session(store)
    await sync.setRelayPosts([])
    let model = PostDetailModel(session: session, post: post.id)
    let run = Task { await model.run() }
    defer { run.cancel() }
    await eventually { await !sync.postQueries.isEmpty && !model.asking }
    let asked = await sync.postQueries.count
    store.setFailing(true)
    await pull(model)
    #expect(model.problem != nil && model.rows.pulls?.said == nil)
    #expect(await sync.postQueries.count == asked)
  }
}

extension TimelineRowModel {
  /// The post a row of a detail draws.
  fileprivate var shownPost: HomePost? {
    if case .thread(let row) = content { row.post } else { nil }
  }
}
