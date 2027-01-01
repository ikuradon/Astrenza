import DebugTimelineWorld
import HomeTimeline
import NostrKit
import SwiftUI
import Testing
import TimelineRows

@testable import Astrenza
@testable import TimelineSources

/// What is read in a post's detail stays where it is on the screen, in the list as the app shows it (TL-1).
@MainActor @Suite(.hangCap)
struct PostDetailReadingTests {
  private let alice = TestSigner(label: "post-reading-alice")
  private let bob = TestSigner(label: "post-reading-bob")

  private func reply(_ second: Int64, to parent: Event, root: Event, lines: Int = 1) -> Event {
    bob.sign(
      createdAt: second, kind: 1, tags: [["e", root.id.hex, "", "root"], ["e", parent.id.hex, "", "reply"]],
      content: Array(repeating: "reply \(second)", count: lines).joined(separator: "\n"))
  }

  /// A detail in a window, over a store the test fills.
  @MainActor private final class Shown {
    let model: PostDetailModel
    private let opened: EventID
    private let store: RecordingStore
    private let feed: PostThreadFeed
    private let window: UIWindow

    init(_ opened: Event, _ others: [Event]) async throws {
      self.opened = opened.id
      store = RecordingStore([opened] + others)
      feed = PostThreadFeed(store: store)
      let backend = FakeBackend()
      backend.timelineStore = store
      let session = try AccountSession(account: FixtureData.account, backend: backend)
      await session.start()
      model = PostDetailModel(session: session, post: opened.id)
      let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      window = UIWindow(windowScene: scene)
      window.rootViewController = UIHostingController(rootView: PostDetailView(model: model))
      window.isHidden = false
      try await take([])
      await eventually { self.place(opened.id).map { abs($0) < 0.5 } == true }
    }

    func close() { window.isHidden = true }

    func take(_ events: [Event]) async throws {
      store.add(events)
      model.source.take(try await feed.read(.id(opened)))
    }

    /// Scrolls until the post begins at the top edge. Rows are measured as they come near, so the last ones move while
    /// the list goes there.
    func goTo(_ id: EventID) async throws { try await goTo(HomeTimelineSource.rowID(id)) }

    /// Until the row begins `offset` points below it.
    func goTo(_ row: TimelineRowID, offset: CGFloat = 0) async throws {
      await eventually { self.frame(row) != nil }
      let list = try #require(Self.collection(in: window))
      for _ in 0..<20 { list.contentOffset.y += try #require(frame(row)?.minY) - offset }
      #expect(abs(try #require(frame(row)?.minY) - offset) < 0.5)
    }

    func index(_ id: EventID) -> Int? { model.rows.rowIDs.firstIndex(of: HomeTimelineSource.rowID(id)) }

    /// How far below the top edge the post begins.
    func place(_ id: EventID) -> CGFloat? { frame(HomeTimelineSource.rowID(id))?.minY }

    /// Where the row is, from the top edge.
    func frame(_ row: TimelineRowID) -> CGRect? {
      guard let list = Self.collection(in: window), let index = model.rows.rowIDs.firstIndex(of: row) else {
        return nil
      }
      return list.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame
        .offsetBy(dx: 0, dy: -list.contentOffset.y - list.contentInset.top)
    }

    private static func collection(in view: UIView) -> UICollectionView? {
      (view as? UICollectionView) ?? view.subviews.lazy.compactMap { collection(in: $0) }.first
    }
  }

  /// A reply far down answers a post that is not there yet. That one arrives and has its place far above, with the reply
  /// under it: the reply does not leave the reader.
  @Test func theReplyBeingReadStaysWhenThePostItAnswersArrives() async throws {
    let opened = alice.sign(createdAt: 100, kind: 1, content: "a post")
    let others = (0..<40).map { reply(200 + Int64($0) * 10, to: opened, root: opened) }
    let gone = reply(225, to: others[2], root: opened)
    let read = reply(405, to: gone, root: opened)
    let shown = try await Shown(opened, [read] + others)
    defer { shown.close() }
    try await shown.goTo(read.id)
    let before = try #require(shown.index(read.id))
    try await shown.take([gone])
    await eventually { shown.index(read.id).map { $0 < before - 10 } == true }
    #expect(abs(try #require(shown.place(read.id))) < 0.5, "the reply being read moved")
  }

  /// The words after a quote in the opened post are read when the quoted post arrives: its card, above the screen or cut by
  /// its top edge, grows, and they stay.
  @Test(arguments: [0, 24]) func theWordsUnderAnOpenedPostsCardStayWhenItGrows(offset: CGFloat) async throws {
    let quoted = bob.sign(createdAt: 50, kind: 1, content: Array(repeating: "quoted", count: 6).joined(separator: "\n"))
    func lines(_ word: String) -> String { Array(repeating: word, count: 40).joined(separator: "\n") }
    let opened = alice.sign(
      createdAt: 100, kind: 1,
      content: "\(lines("before"))\n\(try NostrURI.uri(for: .note(quoted.id)))\n\(lines("after"))")
    let shown = try await Shown(opened, [])
    defer { shown.close() }
    let (card, words) = (shown.model.rows.rowIDs[1], shown.model.rows.rowIDs[2])
    try await shown.goTo(words, offset: offset)
    let before = try #require(shown.frame(card)?.height)
    try await shown.take([quoted])
    await eventually { shown.frame(card).map { $0.height > before + 40 } == true }
    #expect(abs(try #require(shown.frame(words)?.minY) - offset) < 0.5, "the words being read moved")
  }

  /// The reader went up to the third post above, the last that is known of, with the opened one far below. It arrives
  /// with those above it: it neither collapses nor moves.
  @Test func theParentBeingReadStaysWhenOthersArriveAboveIt() async throws {
    var chain = [alice.sign(createdAt: 100, kind: 1, content: "the start")]
    for second in Int64(101)...106 {
      chain.append(reply(second, to: chain[chain.count - 1], root: chain[0], lines: 10))
    }
    let read = chain[3]
    // Without the start, which would have its place on top at once.
    let shown = try await Shown(chain[6], [chain[4], chain[5]])
    defer { shown.close() }
    try await shown.goTo(read.id)
    try await shown.take([read, chain[2], chain[1]])
    await eventually { shown.model.rows.rowIDs.first == PostThreadRows.earlierID }
    #expect(abs(shown.place(read.id) ?? .infinity) < 0.5, "the post being read is gone or moved")
  }
}
