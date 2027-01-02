import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import Store

/// What a clean-up leaves for what refers to it (docs/spec.md, "Storage"), beside what a tag names (`CleanUpTests`).
struct CleanUpKeptTests {
  static let own = CleanUpTests.own
  static let friend = CleanUpTests.friend
  static let quiet = CleanUpTests.quiet
  static let hex = CleanUpTests.account.hex

  private static func note(_ second: Int64, by signer: TestSigner = friend, tags: [NostrKit.Tag] = []) -> Event {
    CleanUpTests.note(second, by: signer, tags: tags)
  }

  /// As a client writes a quote that knows no `q` tags.
  private static func note(_ second: Int64, by signer: TestSigner = friend, linking entity: NIP19Entity) throws -> Event
  {
    signer.sign(createdAt: second, kind: 1, content: "Look: \(try NostrURI.uri(for: entity))")
  }

  /// Whatever the reason a post stays for: without the post it quotes or answers there is a hole in its row.
  @Test func whatAPostThatStaysShowsStays() throws {
    let store = try GRDBStore()
    let shown = (0..<6).map { Self.note(100 + Int64($0)) }
    let (mentionQuotes, answered, pinnedQuotes, savedQuotes, repostedQuotes) = (
      shown[0], shown[1], shown[2], shown[3], shown[4]
    )
    let mention = Self.note(200, tags: [["p", Self.hex], ["q", mentionQuotes.id.hex]])
    let answer = Self.note(201, tags: [["e", answered.id.hex, "", "root"], ["p", Self.hex]])
    let pinned = Self.note(202, tags: [["q", pinnedQuotes.id.hex]])
    let pins = Self.quiet.sign(createdAt: 203, kind: 10_001, tags: [["e", pinned.id.hex]], content: "")
    let saved = Self.note(204, tags: [["q", savedQuotes.id.hex]])
    let bookmarks = Self.own.sign(createdAt: 205, kind: 10_003, tags: [["e", saved.id.hex]], content: "")
    let reposted = Self.note(206, tags: [["q", repostedQuotes.id.hex]])
    let repost = Self.quiet.sign(createdAt: 1_000, kind: 6, tags: [["e", reposted.id.hex]], content: "")
    // Nobody shows this one, so it goes with what it quotes.
    let going = Self.note(207, tags: [["q", shown[5].id.hex]])
    _ = try store.ingest(
      shown + [mention, answer, pinned, pins, saved, bookmarks, reposted, repost, going], from: CleanUpTests.relay)
    let policy = CleanUpTests.policy(before: 500)
    #expect(try store.estimate(policy, size: store.size()).count == 2)
    #expect(try Set(store.evict(policy).evicted) == [shown[5].id, going.id])
  }

  /// A quote can be an address in the text and nothing else. So can one that comes while old posts are being deleted.
  @Test func aPostLinkedInATextStays() throws {
    let store = try GRDBStore()
    let old = (0..<5).map { Self.note(100 + Int64($0)) }
    let quotes = [
      try Self.note(1_000, linking: .note(old[1].id)),
      // The account's own, as old as what it quotes.
      try Self.note(150, by: Self.own, linking: .nevent(EventPointer(id: old[2].id, relays: ["wss://a.example"]))),
    ]
    // The post that goes first is the newest one stored, whose number in the store the next one gets.
    _ = try store.ingest(quotes + old.reversed(), from: CleanUpTests.relay)
    let first = try store.evict(CleanUpTests.policy(before: 500, limit: 1))
    #expect(first.evicted == [old[0].id])
    _ = try store.ingest([try Self.note(1_001, linking: .note(old[3].id))], from: CleanUpTests.relay)
    #expect(try store.evict(CleanUpTests.policy(before: 500, from: 100)).evicted == [old[4].id])
  }

  /// An article is named by its address, in a tag or in the text, and one nobody shows any more goes.
  @Test func anArticleThatIsQuotedStays() throws {
    let store = try GRDBStore()
    let articles = ["tag", "text", "nobody"].map {
      Self.quiet.sign(createdAt: 100, kind: PostKinds.article, tags: [["d", $0]], content: "text")
    }
    let addresses = try articles.map { try #require($0.articleAddress) }
    let quotes = [
      Self.note(1_000, tags: [["q", addresses[0].description]]),
      try Self.note(1_001, linking: .naddr(AddressPointer(coordinate: addresses[1]))),
    ]
    _ = try store.ingest(articles + quotes, from: CleanUpTests.relay)
    #expect(try store.evict(CleanUpTests.policy(before: 500)).evicted == [articles[2].id])
  }

  /// The tag that names who paid is the server's choice; the request in the receipt always does.
  @Test func aZapTheAccountPaidStaysWithoutATagThatNamesIt() throws {
    let store = try GRDBStore()
    let posts = [Self.note(100), Self.note(101)]
    let receipts = zip([Self.own, Self.quiet], posts).map { payer, post in
      let tags: [NostrKit.Tag] = [["p", Self.friend.publicKey.hex], ["e", post.id.hex]]
      let request = payer.sign(createdAt: 110, kind: 9_734, tags: tags, content: "")
      return Self.quiet.sign(
        createdAt: 111, kind: 9_735, tags: tags + [["description", request.rawJSONString]], content: "")
    }
    _ = try store.ingest(posts + receipts, from: CleanUpTests.relay)
    #expect(try Set(store.evict(CleanUpTests.policy(before: 500)).evicted) == [posts[1].id, receipts[1].id])
  }

  /// A picture post came because a post named it. No relay said it sent all of them, so its going cuts no coverage and
  /// opens no gap; a note that goes with it does.
  @Test func aPicturePostThatGoesCutsNoCoverage() throws {
    let store = try GRDBStore()
    func pictures(_ second: Int64) -> Event { CleanUpTests.friend.sign(createdAt: second, kind: 20, content: "") }
    let (picture, later, shown) = (pictures(150), pictures(180), pictures(120))
    _ = try store.ingest(
      [picture, shown, CleanUpTests.note(400, tags: [["q", shown.id.hex]])], from: CleanUpTests.relay)
    let shape = CleanUpTests.shape([CleanUpTests.friend])
    try store.recordCompleted(
      CoverageInterval(relay: CleanUpTests.relay, shape: shape, since: 0, until: 1_000), account: CleanUpTests.account)
    try store.saveDepth(100, of: "deep", account: CleanUpTests.account)
    let report = try store.evict(CleanUpTests.policy(before: 200))
    #expect(report.evicted == [picture.id] && report.through == 150 && report.shrunkCoverage == 0)
    #expect(
      try store.completedIntervals(relay: CleanUpTests.relay, shape: shape, account: CleanUpTests.account) == [
        0...1_000
      ])
    #expect(try store.depth(of: "deep", account: CleanUpTests.account) == 100)
    _ = try store.ingest([CleanUpTests.note(130), later], from: CleanUpTests.relay)
    #expect(try store.evict(CleanUpTests.policy(before: 200)).evicted.count == 2)
    #expect(
      try store.completedIntervals(relay: CleanUpTests.relay, shape: shape, account: CleanUpTests.account) == [
        131...1_000
      ])
  }

  /// A post that comes after the newest one went gets its number in the store, and not what that one linked to.
  @Test func whatADeletedPostLinkedToGoesThoughItsNumberIsUsedAgain() throws {
    let store = try GRDBStore()
    let linked = Self.note(300)
    let links = try Self.note(100, linking: .note(linked.id))
    _ = try store.ingest([linked, links], from: CleanUpTests.relay)
    #expect(try store.evict(CleanUpTests.policy(before: 200)).evicted == [links.id])
    _ = try store.ingest([Self.note(1_000)], from: CleanUpTests.relay)
    #expect(try store.evict(CleanUpTests.policy(before: 500)).evicted == [linked.id])
  }
}
