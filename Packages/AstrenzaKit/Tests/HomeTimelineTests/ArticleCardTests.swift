import NostrKit
import NostrTestSupport
import ResolverCore
import Testing

@testable import HomeTimeline

private let alice = TestSigner(label: "article-alice")
private let bob = TestSigner(label: "article-bob")
private let picture = "https://media.example.com/article.jpg"

/// A version of Bob's article "a", written at `second`.
private func article(_ second: Int64, _ title: String? = "A title", name: String = "a", by author: TestSigner = bob)
  -> Event
{
  let tags: [NostrKit.Tag] = [["d", name], ["summary", "What it\nis about"], ["image", picture]]
  return author.sign(
    createdAt: second, kind: PostKinds.article, tags: tags + (title.map { [["title", $0]] } ?? []),
    content: "# Markdown\nwith a [link](https://example.com/inside)")
}

private func post(_ second: Int64, _ content: String = "look", tags: [NostrKit.Tag] = []) -> Event {
  alice.sign(createdAt: second, kind: 1, tags: tags, content: content)
}

private func address(_ name: String = "a", by author: TestSigner = bob) -> EventCoordinate {
  EventCoordinate(kind: PostKinds.article, pubkey: author.publicKey, identifier: name)
}

private func home(_ events: [Event], context: [Event] = []) -> HomeMaterializer {
  var home = HomeMaterializer(authors: [alice.publicKey])
  _ = home.start(events, context: context, cut: false)
  return home
}

/// An article (NIP-23) in a card (docs/spec.md, "A post in a list"): a post names it by its address.
struct ArticleCardTests {
  /// Named in the text or in a `q` tag, it is looked for by its address, where both say, and shows what describes it.
  @Test func anAddressBecomesTheArticlesCard() throws {
    let pointer = AddressPointer(coordinate: address(), relays: ["wss://text.example.com"])
    let quoting = post(
      200, "read \(try NostrURI.uri(for: .naddr(pointer)))",
      tags: [["q", address().description, "wss://tag.example.com", bob.publicKey.hex]])
    var home = home([quoting])
    let waiting = try #require(home.post(quoting.id))
    #expect(waiting.text == "read" && waiting.card?.state == .loading)
    #expect(
      waiting.resolveJobs(ready: { _, _ in true }, loadable: { _ in true }).contains(.note(.address(address()))))
    #expect(waiting.card?.hints.explicit == ["wss://text.example.com", "wss://tag.example.com"])
    #expect(waiting.card?.hints.author == bob.publicKey)

    #expect(home.ingest([article(100)]).resolved == [quoting.id])
    let shown = try #require(home.post(quoting.id)?.quotedPost)
    #expect(shown.article == HomeArticle(address: address(), title: "A title"))
    #expect(shown.runs == [.text("What it is about")] && shown.link == nil && shown.quote == nil)
    guard case .media(let media) = shown.body else {
      Issue.record("no picture")
      return
    }
    #expect(media.map(\.url) == [picture])
  }

  /// The card changes its words when the author changes the article, which can change its height: the row's layout says
  /// so. An older version that comes late changes nothing.
  @Test func aNewerVersionTakesThePlaceOfTheOlderOne() throws {
    let quoting = post(200, tags: [["q", address().description]])
    let repost = alice.sign(
      createdAt: 210, kind: 16, tags: [["e", article(100).id.hex], ["a", address().description], ["k", "30023"]],
      content: "")
    // By the id of an old version.
    let old = post(220, tags: [["q", article(100).id.hex]])
    var home = home([quoting, old], context: [article(100)])
    func title(_ event: Event) -> String? { home.post(event.id)?.quotedPost?.article?.title }
    let before = home.post(quoting.id)?.rowLayout(loadable: { _ in true })
    #expect(title(quoting) == "A title" && title(old) == "A title")

    #expect(home.waitsForCard(article(300, "Another title")))
    #expect(Set(home.ingest([article(300, "Another title")]).resolved) == [quoting.id, old.id])
    #expect(title(quoting) == "Another title" && title(old) == "Another title")
    #expect(home.post(quoting.id)?.rowLayout(loadable: { _ in true }) != before)

    #expect(!home.waitsForCard(article(150, "An older title")))
    #expect(home.ingest([article(150, "An older title")]).resolved.isEmpty)
    #expect(title(quoting) == "Another title")
    #expect(HomePost(event: repost)?.repostTarget == .address(address()))
  }

  /// The line of an answer leads where the card leads, to the article: no relay may have the version of then any more.
  @Test func theLineOfAnAnswerOpensTheArticle() {
    let old = article(100)
    let answer = post(200, "yes", tags: [["e", old.id.hex, "", "root"], ["p", bob.publicKey.hex]])
    var home = home([answer])
    #expect(home.post(answer.id)?.answered?.opens == .id(old.id))
    _ = home.ingest([old])
    #expect(home.post(answer.id)?.answered?.opens == .address(address()))
  }

  /// A `d` tag or an author that is not the address's is another article.
  @Test func anotherArticleDoesNotFillTheCard() {
    let quoting = post(200, tags: [["q", address().description]])
    var home = home([quoting])
    for other in [article(100, name: "b"), article(100, by: alice)] {
      #expect(!home.waitsForCard(other) && home.ingest([other]).resolved.isEmpty)
    }
    #expect(home.post(quoting.id)?.card?.state == .loading)
  }

  /// Its author takes it back by its address (NIP-09), with every version up to then. Nobody else can.
  @Test func aDeletionByTheAddressTakesItBack() {
    let quoting = post(200, tags: [["q", address().description]])
    var home = home([quoting], context: [article(100)])
    func deletion(_ signer: TestSigner, _ second: Int64) -> Event {
      signer.sign(createdAt: second, kind: 5, tags: [["a", address().description]], content: "")
    }
    #expect(home.ingest([deletion(alice, 400)]).resolved.isEmpty)
    #expect(home.ingest([deletion(bob, 90)]).resolved.isEmpty, "it is older than the version shown")
    #expect(home.ingest([deletion(bob, 300)]).resolved == [quoting.id])
    #expect(home.post(quoting.id)?.card?.note?.isDeleted == true && home.post(quoting.id)?.quotedPost == nil)
    #expect(home.ingest([article(500, "Written again")]).resolved == [quoting.id])
    #expect(home.post(quoting.id)?.quotedPost?.article?.title == "Written again")
  }
}
