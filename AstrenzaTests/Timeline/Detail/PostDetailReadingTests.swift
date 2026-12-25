import DebugTimelineWorld
import HomeTimeline
import NostrKit
import SwiftUI
import Testing

@testable import Astrenza
@testable import TimelineSources

/// What is read in a post's detail stays where it is on the screen, in the list as the app shows it (TL-1).
@MainActor @Suite(.hangCap)
struct PostDetailReadingTests {
  private let alice = TestSigner(label: "post-reading-alice")
  private let bob = TestSigner(label: "post-reading-bob")

  private func reply(_ second: Int64, to parent: Event, root: Event) -> Event {
    bob.sign(
      createdAt: second, kind: 1, tags: [["e", root.id.hex, "", "root"], ["e", parent.id.hex, "", "reply"]],
      content: "reply \(second)")
  }

  /// A reply far down answers a post that is not there yet. That one arrives and has its place far above, with the reply
  /// under it: the reply does not leave the reader.
  @Test func theReplyBeingReadStaysWhenThePostItAnswersArrives() async throws {
    let opened = alice.sign(createdAt: 100, kind: 1, content: "a post")
    let others = (0..<40).map { reply(200 + Int64($0) * 10, to: opened, root: opened) }
    let gone = reply(225, to: others[2], root: opened)
    let read = reply(405, to: gone, root: opened)
    let store = RecordingStore([opened, read] + others)
    let backend = FakeBackend()
    backend.timelineStore = store
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    await session.start()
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
    model.source.take(try await feed.read(opened.id))
    await eventually { place(opened.id).map { abs($0) < 0.5 } == true && place(read.id) != nil }
    let list = try #require(collection(in: window))
    // Rows are measured as they come near, so the last ones move while the list goes there.
    for _ in 0..<20 { list.contentOffset.y += try #require(place(read.id)) }
    #expect(abs(try #require(place(read.id))) < 0.5)

    let row = HomeTimelineSource.rowID(read.id)
    let before = try #require(model.rows.rowIDs.firstIndex(of: row))
    store.add([gone])
    model.source.take(try await feed.read(opened.id))
    await eventually { model.rows.rowIDs.firstIndex(of: row).map { $0 < before - 10 } == true }
    #expect(abs(try #require(place(read.id))) < 0.5, "the reply being read moved")
  }

  private func collection(in view: UIView) -> UICollectionView? {
    (view as? UICollectionView) ?? view.subviews.lazy.compactMap { collection(in: $0) }.first
  }
}
