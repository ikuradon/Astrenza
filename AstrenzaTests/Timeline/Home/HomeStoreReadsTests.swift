import DebugTimelineWorld
import HomeTimeline
import NostrKit
import StoreCore
import Testing

@testable import Astrenza

/// The home timeline's store reads (decision 0002, M2b-6b): every page and every later batch carries the stored
/// deletions naming its posts and the stored profiles of their authors, since the store applies no deletion and never
/// feeds a stored event again.
struct HomeStoreReadsTests {
  let alice = TestSigner(label: "reads-alice")
  let bob = TestSigner(label: "reads-bob")
  let carol = TestSigner(label: "reads-carol")

  private func store(_ events: [Event]) -> InMemoryStore {
    var store = InMemoryStore()
    _ = store.insert(events.compactMap(VerifiedEvent.init(verifying:)), from: nil)
    return store
  }

  private func note(_ signer: TestSigner, _ second: Int64, tags: [NostrKit.Tag] = []) -> Event {
    signer.sign(createdAt: second, kind: 1, tags: tags, content: "note \(second)")
  }

  private func profile(_ signer: TestSigner, _ second: Int64, _ name: String) -> Event {
    signer.sign(createdAt: second, kind: 0, content: "{\"name\":\"\(name)\"}")
  }

  private func deletion(_ signer: TestSigner, _ second: Int64, of id: EventID) -> Event {
    signer.sign(createdAt: second, kind: 5, tags: [["e", id.hex]], content: "")
  }

  /// Scenarios C and D: a later batch brings a post of an author with a stored profile but nothing on the page, and a
  /// post whose deletion is stored (older than the page, or the post was evicted).
  @Test func aLaterBatchGetsTheStoredProfileAndDeletion() throws {
    let deleted = note(bob, 50)
    var events = [note(alice, 300), note(alice, 200)]
    events += [profile(bob, 10, "Bob"), deletion(bob, 60, of: deleted.id)]
    var store = store(events)
    var home = HomeMaterializer(authors: [alice.publicKey, bob.publicKey])
    let first = try HomeStoreReads.firstPage(store, authors: [alice.publicKey, bob.publicKey])
    _ = home.start(first.events, cut: first.cut)
    let later = note(bob, 250)
    _ = store.insert([later, deleted].compactMap(VerifiedEvent.init(verifying:)), from: nil)
    let feed = try HomeStoreReads.feed([later, deleted], in: store) { home.profile($0) != nil }
    let update = home.ingest(feed)
    #expect(update.late == [later.id])
    #expect(home.post(later.id)?.profile?.name == "Bob")
    #expect(home.post(deleted.id) == nil)
    #expect(home.isRemoved(deleted.id))
  }

  /// With an empty page, the first page reads nothing, and the first batch still gets its context.
  @Test func anEmptyPageThenABatchGetsItsContext() throws {
    let deleted = note(bob, 50)
    var store = store([profile(bob, 10, "Bob"), deletion(bob, 60, of: deleted.id)])
    let first = try HomeStoreReads.firstPage(store, authors: [alice.publicKey, bob.publicKey])
    #expect(first.events.isEmpty)
    var home = HomeMaterializer(authors: [alice.publicKey, bob.publicKey])
    _ = home.start(first.events, cut: first.cut)
    let later = note(bob, 100)
    _ = store.insert([later, deleted].compactMap(VerifiedEvent.init(verifying:)), from: nil)
    let update = home.ingest(try HomeStoreReads.feed([later, deleted], in: store) { home.profile($0) != nil })
    #expect(update.appended == [later.id])
    #expect(home.post(later.id)?.profile?.name == "Bob")
    #expect(home.isRemoved(deleted.id))
  }

  /// The first page carries every stored deletion naming a page post, whatever its time, and the profiles of the
  /// page's authors and of its repost targets' authors.
  @Test func theFirstPageCarriesItsDeletionsAndProfiles() throws {
    let target = note(carol, 20)
    let deleted = note(alice, 300)
    let page = [
      deleted, note(bob, 200),
      alice.sign(createdAt: 100, kind: 6, tags: [["e", target.id.hex], ["p", carol.publicKey.hex]], content: ""),
    ]
    let skewed = deletion(alice, 1, of: deleted.id)
    let store = store(page + [target, skewed, profile(bob, 5, "Bob"), profile(carol, 5, "Carol")])
    let first = try HomeStoreReads.firstPage(store, authors: [alice.publicKey, bob.publicKey])
    #expect(first.events.contains(skewed))
    var home = HomeMaterializer(authors: [alice.publicKey, bob.publicKey])
    let rows = home.start(first.events, cut: first.cut)
    #expect(rows == [page[1], page[2]].map { HomeRow.post($0.id) })
    #expect(home.post(page[1].id)?.profile?.name == "Bob")
    guard case .repost(_, _, let shown?)? = home.post(page[2].id)?.body else {
      Issue.record("the repost shows no note")
      return
    }
    #expect(shown.profile?.name == "Carol")
  }

  /// A batch reads no profile the materializer already knows.
  @Test func aKnownAuthorsProfileIsNotReadAgain() throws {
    let store = store([profile(bob, 10, "Bob")])
    let feed = try HomeStoreReads.feed([note(bob, 100)], in: store) { _ in true }
    #expect(feed.allSatisfy { $0.kind == 1 })
  }
}
