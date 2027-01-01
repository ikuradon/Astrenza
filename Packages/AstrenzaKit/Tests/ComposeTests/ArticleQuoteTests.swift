import Compose
import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import Testing

struct ArticleQuoteTests {
  /// An article is quoted by its address, in the text and in the `q` tag, so that the quote shows what it says by then.
  @Test func anArticleIsQuotedByItsAddress() throws {
    let (me, alice) = (TestSigner(label: "article-quote-me"), TestSigner(label: "article-quote-alice"))
    let relay = RelayURL("wss://relay.example.com")
    let article = alice.sign(createdAt: 1, kind: 30_023, tags: [["d", "a:b"], ["title", "A title"]], content: "text")
    let draft = try EventDraft.quote("look", of: article, seenOn: relay, by: me.publicKey, createdAt: 2)
    let coordinate = EventCoordinate(kind: 30_023, pubkey: alice.publicKey, identifier: "a:b")
    let pointer = AddressPointer(coordinate: coordinate, relays: [relay.string])
    #expect(draft.content == "look\n\(try NostrURI.uri(for: .naddr(pointer)))")
    let quote = me.sign(createdAt: 2, kind: 1, tags: draft.tags, content: draft.content)
    #expect(quote.quotes == [.address(coordinate, relay: relay.string)])
    #expect(draft.tags.contains(["p", alice.publicKey.hex]))
  }
}
