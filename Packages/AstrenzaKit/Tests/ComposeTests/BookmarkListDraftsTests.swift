import Compose
import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import Testing

/// The account's list of bookmarks (docs/spec.md, "Profile"), changed on top of the newest one.
struct BookmarkListDraftsTests {
  private let me = TestSigner(label: "bookmarks-me")
  private let now: Int64 = 1_700_000_100

  private func post(_ number: Int64) -> EventID { me.sign(createdAt: number, kind: 1, content: "post \(number)").id }

  /// Another app wrote the list: a hashtag, a link, a tag nobody knows, one it cannot read and a private part. What is
  /// added comes last, and nothing else moves.
  @Test func whatAnotherAppPutInStaysInItsOrder() throws {
    let tags: [NostrKit.Tag] = [
      ["e", post(1).hex, "wss://old.example.com", me.publicKey.hex], ["t", "tulips"], ["r", "https://example.com/a"],
      ["e", post(2).hex], ["colour", "green", "", "x"], ["e", "no id"], ["a", "30004:\(me.publicKey.hex):set"],
    ]
    let list = me.sign(createdAt: now + 500, kind: 10_003, tags: tags, content: "a private part")
    let relay = RelayURL("wss://relay.example.com")
    let more = [BookmarkChange(post: .id(post(3)), isSet: true, relay: relay), .init(post: .id(post(4)), isSet: true)]
    let added = try #require(EventDraft.bookmarkList(list, more, createdAt: now))
    #expect(added.kind == 10_003 && added.content == "a private part" && added.createdAt == now + 501)
    #expect(added.tags == tags + [["e", post(3).hex, "wss://relay.example.com"], ["e", post(4).hex]])
    let removed = try #require(EventDraft.bookmarkList(list, [.init(post: .id(post(1)), isSet: false)], createdAt: now))
    #expect(removed.tags == Array(tags.dropFirst()) && removed.content == "a private part")
    #expect(EventDraft.bookmarkList(list, [.init(post: .id(post(2)), isSet: true)], createdAt: now) == nil)
    #expect(EventDraft.bookmarkList(nil, [.init(post: .id(post(1)), isSet: false)], createdAt: now) == nil)
  }

  /// An article goes in by its address, which its next version keeps, and leaves with the version another app named.
  @Test func anArticleIsKeptByItsAddress() throws {
    let address = try #require(EventCoordinate("30023:\(me.publicKey.hex):essay"))
    let article = BookmarkChange(post: .address(address), version: post(7), isSet: true)
    let list = try #require(EventDraft.bookmarkList(nil, [article], createdAt: now))
    #expect(list.tags == [["a", address.description]])
    let both = me.sign(
      createdAt: 1, kind: 10_003, tags: [["a", address.description], ["e", post(7).hex], ["e", post(1).hex]],
      content: "")
    #expect(BookmarkList.entries(in: both).map(\.name) == [.id(post(1)), .id(post(7)), .address(address)])
    let gone = BookmarkChange(post: .address(address), version: post(7), isSet: false)
    #expect(EventDraft.bookmarkList(both, [gone], createdAt: now)?.tags == [["e", post(1).hex]])
  }
}
