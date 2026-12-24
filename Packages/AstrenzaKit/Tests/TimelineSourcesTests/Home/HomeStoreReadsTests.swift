import HomeTimeline
import NostrKit
import NostrTestSupport
import StoreCore
import Testing

@testable import TimelineSources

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

  /// A batch the store inserted, fed with the context read for it, as the app feeds it.
  private func ingest(_ events: [Event], into home: inout HomeMaterializer, from store: some EventStore) throws
    -> HomeUpdate
  {
    let context = try HomeStoreReads.context(for: events, in: store) { home.profile($0) != nil }
    return home.ingest(events, context: context)
  }

  private func repost(_ signer: TestSigner, _ second: Int64, of target: Event) -> Event {
    signer.sign(createdAt: second, kind: 6, tags: [["e", target.id.hex], ["p", target.pubkey.hex]], content: "")
  }

  private func deletion(_ signer: TestSigner, _ second: Int64, of id: EventID) -> Event {
    signer.sign(createdAt: second, kind: 5, tags: [["e", id.hex]], content: "")
  }

  /// A page brings what its replies answer, also the reply a repost shows, with the names.
  @Test func aPageBringsThePostsItsRepliesAnswer() throws {
    let (parent, other) = (note(bob, 50), note(carol, 60))
    let reply = note(alice, 100, tags: [["e", parent.id.hex, "", "reply"]])
    let reposted = note(bob, 110, tags: [["e", other.id.hex, "", "reply"]])
    let (names, share) = ([profile(bob, 10, "Bob"), profile(carol, 10, "Carol")], repost(alice, 200, of: reposted))
    let page = try HomeStoreReads.firstPage(
      store([parent, other, reply, reposted, share] + names), authors: [alice.publicKey])
    var home = HomeMaterializer(authors: [alice.publicKey])
    _ = home.start(page.events, context: page.context, cut: page.cut)
    let lines = [home.post(reply.id)?.answered, home.post(share.id)?.repostedPost?.answered]
    #expect(lines.map { $0?.name } == ["Bob", "Carol"])
    #expect(lines.map { $0?.card.post?.text } == ["note 50", "note 60"])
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
    _ = home.start(first.events, context: first.context, cut: first.cut)
    let later = note(bob, 250)
    _ = store.insert([later, deleted].compactMap(VerifiedEvent.init(verifying:)), from: nil)
    let update = try ingest([later, deleted], into: &home, from: store)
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
    #expect(first.events.isEmpty && first.context.isEmpty)
    var home = HomeMaterializer(authors: [alice.publicKey, bob.publicKey])
    _ = home.start(first.events, context: first.context, cut: first.cut)
    let later = note(bob, 100)
    _ = store.insert([later, deleted].compactMap(VerifiedEvent.init(verifying:)), from: nil)
    let update = try ingest([later, deleted], into: &home, from: store)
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
    #expect(first.context.contains(skewed))
    var home = HomeMaterializer(authors: [alice.publicKey, bob.publicKey])
    let rows = home.start(first.events, context: first.context, cut: first.cut)
    #expect(rows == [page[1], page[2]].map { HomeRow.post($0.id) })
    #expect(home.post(page[1].id)?.profile?.name == "Bob")
    guard case .repost(_, _, let shown?)? = home.post(page[2].id)?.body else {
      Issue.record("the repost shows no note")
      return
    }
    #expect(shown.profile?.name == "Carol")
  }

  /// A repost draws its target as a full post, quote card included: a page and a later batch read the note the
  /// target quotes, its deletions and its author's profile, one level down; a quote's quote is not read.
  @Test func aRepostsTargetBringsTheNoteItQuotes() throws {
    let dave = TestSigner(label: "reads-dave")
    let quoted = note(dave, 20)
    let target = note(carol, 50, tags: [["q", quoted.id.hex]])
    let shared = repost(alice, 300, of: target)
    let quoting = note(bob, 290, tags: [["q", target.id.hex]])
    let deleted = deletion(dave, 30, of: quoted.id)
    let store = store([shared, quoting, target, quoted, deleted, profile(dave, 5, "Dave")])
    let first = try HomeStoreReads.firstPage(store, authors: [alice.publicKey, bob.publicKey])
    #expect(first.context.contains(quoted) && first.context.contains(deleted))
    var home = HomeMaterializer(authors: [alice.publicKey, bob.publicKey])
    _ = home.start(first.events, context: first.context, cut: first.cut)
    let card = try #require(home.post(shared.id)?.repostedPost?.card?.note)
    #expect(card.isDeleted && card.profile?.name == "Dave")
    // A batch reads it too.
    var later = HomeMaterializer(authors: [alice.publicKey])
    _ = later.start([], cut: false)
    _ = try ingest([shared], into: &later, from: store)
    #expect(later.post(shared.id)?.repostedPost?.card?.note?.isDeleted == true)
    // Only a repost's target brings its quote: a quote card draws no quote of its own.
    let context = try HomeStoreReads.context(for: [quoting], in: store) { _ in false }
    #expect(!context.contains(quoted))
  }

  /// A batch reads no profile the materializer already knows.
  @Test func aKnownAuthorsProfileIsNotReadAgain() throws {
    let store = store([profile(bob, 10, "Bob")])
    let context = try HomeStoreReads.context(for: [note(bob, 100)], in: store) { _ in true }
    #expect(context.isEmpty)
  }

  /// A repost's target by a followed author, far older than the page, is context: the cut page shows the repost with
  /// its card, and the window still ends right below the page's oldest post with the gap row (no row of its own above
  /// the gap).
  @Test func aCutPageShowsAnOldRepostTargetOnlyInItsCard() throws {
    let old = note(bob, 10)
    let shared = repost(alice, 2_000, of: old)
    let page = (0..<HomeStoreReads.pageLimit - 1).map { note(alice, 1_000 + Int64($0)) } + [shared]
    let store = store(page + [old, note(bob, 500)])
    let first = try HomeStoreReads.firstPage(store, authors: [alice.publicKey, bob.publicKey])
    #expect(first.cut)
    #expect(first.context.contains(old))
    var home = HomeMaterializer(authors: [alice.publicKey, bob.publicKey])
    let rows = home.start(first.events, context: first.context, cut: first.cut)
    #expect(rows.count == HomeStoreReads.pageLimit + 1)
    #expect(!rows.contains(.post(old.id)))
    #expect(rows.suffix(2) == [.post(page[0].id), .gap])
    guard case .repost(_, _, let shown?)? = home.post(shared.id)?.body else {
      Issue.record("the repost shows no note")
      return
    }
    #expect(shown.text == old.content)
  }

  /// The people a text mentions come with their stored profiles, so a stored name is there in the row's first measure.
  @Test func aBatchGetsTheStoredProfilesOfThePeopleItMentions() throws {
    let mentioning = alice.sign(
      createdAt: 100, kind: 1, content: "hi \(try NostrURI.uri(for: .npub(carol.publicKey)))")
    let store = store([mentioning, profile(carol, 5, "Carol")])
    var home = HomeMaterializer(authors: [alice.publicKey])
    let page = try HomeStoreReads.firstPage(store, authors: [alice.publicKey])
    _ = home.start(page.events, context: page.context, cut: page.cut)
    #expect(home.post(mentioning.id)?.mentionNames == [carol.publicKey: "Carol"])
  }

  /// A quote card's note comes with the batch as context, any kind (another kind shows as unsupported), with the
  /// deletion its author stored and the author's stored profile: the store never feeds a stored event again.
  @Test func aBatchGetsItsQuotedNotesWithTheirDeletionsAndAuthors() throws {
    let quoted = note(carol, 20)
    let article = carol.sign(createdAt: 30, kind: 30_023, tags: [["d", "a"]], content: "an article")
    let deleted = note(carol, 40)
    var store = store([
      quoted, article, deleted, deletion(carol, 50, of: deleted.id), deletion(bob, 60, of: quoted.id),
      profile(carol, 5, "Carol"),
    ])
    var home = HomeMaterializer(authors: [alice.publicKey])
    _ = home.start([], cut: false)
    let quotes = [quoted, article, deleted].enumerated().map { index, target in
      alice.sign(createdAt: 100 + Int64(index), kind: 1, tags: [["q", target.id.hex]], content: "quote \(index)")
    }
    _ = store.insert(quotes.compactMap(VerifiedEvent.init(verifying:)), from: nil)
    _ = try ingest(quotes, into: &home, from: store)
    let cards = quotes.map { home.post($0.id)?.card?.note }
    #expect(cards[0]?.text == "note 20" && cards[0]?.profile?.name == "Carol" && cards[0]?.isDeleted == false)
    #expect(cards[1]?.kind == 30_023 && cards[1]?.isSupported == false)
    #expect(cards[2]?.isDeleted == true)
    #expect(home.post(quoted.id) == nil && home.post(deleted.id) == nil)
  }

  /// A batch's repost of an old stored note by a followed author: the note is the card's context, not a post, so the
  /// window's older bound stays and the older page the sync stores next is appended below the last row, not held back
  /// as late inserts.
  @Test func aRepostOfAnOldFollowedNoteKeepsTheOlderBound() throws {
    var store = store([note(alice, 300), note(bob, 200)])
    var home = HomeMaterializer(authors: [alice.publicKey, bob.publicKey])
    let first = try HomeStoreReads.firstPage(store, authors: [alice.publicKey, bob.publicKey])
    #expect(!first.cut)
    _ = home.start(first.events, context: first.context, cut: first.cut)
    // An earlier session left Bob's old note in the store; Alice reposts it now.
    let old = note(bob, 10)
    let shared = repost(alice, 400, of: old)
    _ = store.insert([old, shared].compactMap(VerifiedEvent.init(verifying:)), from: nil)
    let update = try ingest([shared], into: &home, from: store)
    #expect(update.top == [shared.id])
    #expect(home.post(old.id) == nil)
    #expect(home.order.map(\.createdAt) == [400, 300, 200])
    let older = [note(alice, 150), note(bob, 100)]
    _ = store.insert(older.compactMap(VerifiedEvent.init(verifying:)), from: nil)
    let next = try ingest(older, into: &home, from: store)
    #expect(next.appended == older.map(\.id))
    #expect(next.late.isEmpty)
  }
}
