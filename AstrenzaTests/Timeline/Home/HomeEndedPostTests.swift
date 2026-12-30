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
  /// A new mute dims the ones that ended while they show, like every post, and one dimmed before stays so. A pull takes
  /// them away.
  @Test func aMuteReachesAPostThatEndedWhileItShows() async throws {
    let (bob, carol) = (TestSigner(label: "ended-post-bob"), TestSigner(label: "ended-post-carol"))
    let now = Mutex<Int64>(1_000)
    let store = try GRDBStore(now: { now.withLock(\.self) })
    func post(_ second: Int64, by author: TestSigner, _ tags: [NostrKit.Tag] = []) -> Event {
      author.sign(createdAt: second, kind: 1, tags: tags, content: "post \(second)")
    }
    let ends: [NostrKit.Tag] = [["expiration", "2000"]]
    let (bobs, carols, stays) = (post(300, by: bob, ends), post(200, by: carol, ends), post(100, by: alice))
    _ = try store.insert([bobs, carols, stays].compactMap(VerifiedEvent.init(verifying:)), from: nil)
    let authors = [alice, bob, carol].map(\.publicKey)
    let feed = HomeFeed(store: store, authors: authors, positions: MemoryHomePosition(nil))
    let source = HomeTimelineSource(authors: Set(authors))
    source.mutes.judge = { try? await feed.judge($0) }
    source.start(try await feed.restoringWindow().window)
    source.tick(now: 1)
    func mute(_ people: [TestSigner], version: Int) async {
      let items = people.map { MuteItem(kind: .person, value: $0.publicKey.hex) }
      source.setMutes(MuteRules(items, account: nil, at: 0, version: version))
      await source.mutes.judging?.value
      source.tick(now: 1 + Double(version))
    }
    func mutes() -> [HomeMute?] { [bobs, carols, stays].map { source.post(HomeTimelineSource.rowID($0.id))?.mute } }

    await mute([bob], version: 1)
    #expect(mutes() == [.dimmed, HomeMute.none, HomeMute.none])
    now.withLock { $0 = 3_000 }
    await mute([bob, carol], version: 2)
    #expect(mutes() == [.dimmed, .dimmed, HomeMute.none])
    await source.pullMutes()
    source.tick(now: 4)
    #expect(source.rowIDs.compactMap { source.post($0)?.id } == [stays.id])
  }
}
