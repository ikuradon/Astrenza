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

/// A post its author gave an end (NIP-40; docs/spec.md, "Relays and data"), in the store and the list of the app.
@MainActor
struct HomeEndedPostTests {
  private let alice = TestSigner(label: "ended-post-alice")

  /// It stays under the reader's eyes when its end passes, also when another post comes, and is gone once the list is
  /// loaded again, which opens at its place all the same.
  @Test func aPostThatEndsWhileItShowsGoesWithTheNextLoad() async throws {
    let now = Mutex<Int64>(1_000)
    let store = try GRDBStore(now: { now.withLock(\.self) })
    func add(_ second: Int64, _ tags: [NostrKit.Tag] = []) throws -> Event {
      let post = alice.sign(createdAt: second, kind: 1, tags: tags, content: "post \(second)")
      _ = try store.insert([try #require(VerifiedEvent(verifying: post))], from: nil)
      return post
    }
    let (below, live) = (try add(100), try add(200, [["expiration", "2000"]]))
    let position = MemoryHomePosition(HomeSavedPosition(post: live.id, offset: -12))
    let feed = HomeFeed(store: store, authors: [alice.publicKey], positions: position)
    let source = HomeTimelineSource(authors: [alice.publicKey])
    source.start(try await feed.restoringWindow().window)
    source.tick(now: 1)
    func rows(of source: HomeTimelineSource) -> [EventID] { source.rowIDs.compactMap { source.post($0)?.id } }
    #expect(rows(of: source) == [live.id, below.id])

    now.withLock { $0 = 3_000 }
    let next = try add(300)
    let page = try await feed.judged([next])
    source.receive(page.events, context: page.context)
    source.tick(now: 2)
    #expect(rows(of: source) == [next.id, live.id, below.id])

    let opening = try await HomeFeed(store: store, authors: [alice.publicKey], positions: position).restoringWindow()
    let reloaded = HomeTimelineSource(authors: [alice.publicKey])
    reloaded.start(opening.window)
    reloaded.restore(try #require(opening.restore))
    reloaded.tick(now: 1)
    #expect(rows(of: reloaded) == [next.id, below.id])
    #expect(opening.restore?.order == HomeOrder(createdAt: 200, id: live.id))
  }
}
