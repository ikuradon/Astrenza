import HomeTimeline
import NostrKit
import NostrTestSupport
import SyncCore
import Testing

@testable import TimelineSources

/// The page of an article (NIP-23), opened by its address (docs/spec.md, "Post detail").
@MainActor
struct ArticlePageTests {
  nonisolated static let author = TestSigner(label: "article-page-author")
  nonisolated static let reader = TestSigner(label: "article-page-reader")
  nonisolated static let address = EventCoordinate(
    kind: PostKinds.article, pubkey: author.publicKey, identifier: "an-article")

  private func article(_ second: Int64, _ title: String, name: String = "an-article") -> Event {
    Self.author.sign(
      createdAt: second, kind: PostKinds.article, tags: [["d", name], ["title", title]], content: "text")
  }

  private func title(_ source: PostThreadSource) -> String? {
    (source.thread?.opened.id).flatMap(source.post)?.article?.title
  }

  /// The author changes the article while somebody looks at it: the page shows the new words in the place of the old
  /// ones, and what answers them stays.
  @Test func anArticleThatIsChangedStaysOnItsPage() async throws {
    let versions = [article(100, "First"), article(300, "Changed")]
    let answer = Self.reader.sign(
      createdAt: 200, kind: 1, tags: [["e", versions[0].id.hex, "", "root"]], content: "an answer")
    let store = PostThreadSourceTests.SharedStore([versions[0], answer])
    let feed = PostThreadFeed(store: store)
    let source = PostThreadSource()
    source.take(try await feed.read(.address(Self.address)))
    let place = source.thread?.opened.id
    #expect(title(source) == "First" && source.thread?.replies.map(\.id) == [answer.id])

    #expect(!source.touches([article(400, "Another", name: "another")]))
    #expect(source.touches([versions[1]]))
    store.add([versions[1]])
    source.take(try await feed.read(.address(Self.address)))
    #expect(title(source) == "Changed" && source.thread?.opened.id == place && source.isOpened(versions[1].postName))
    #expect(source.thread?.replies.map(\.id) == [answer.id] && source.thread?.opened.missing == nil)
  }

  /// Not stored, it is waited for by its address, never by an id; a version of it fills the page.
  @Test func anArticleThatIsNotStoredIsWaitedForByItsAddress() async throws {
    let name = PostName.address(Self.address)
    let store = PostThreadSourceTests.SharedStore([])
    let feed = PostThreadFeed(store: store)
    let source = PostThreadSource()
    source.take(try await feed.read(name))
    #expect(source.thread?.opened.missing == .loading && source.openedName == name && source.stored?.isUnread == true)
    source.lookupEnded(NoteLookupResult(notFound: [name]))
    #expect(source.thread?.opened.missing == .notFound)
    let found = article(100, "Found")
    #expect(source.touches([found]))
    store.add([found])
    source.take(try await feed.read(name))
    #expect(title(source) == "Found" && source.thread?.opened.missing == nil)
  }

  /// A link to a version its author changed since, by its id, and a repost of it open the newest one, once a relay sent
  /// the old one.
  @Test func theIdOfAnOldVersionOpensTheNewestOne() async throws {
    let versions = [article(100, "First"), article(300, "Changed")]
    let repost = Self.reader.sign(
      createdAt: 200, kind: 16, tags: [["e", versions[0].id.hex], ["a", Self.address.description], ["k", "30023"]],
      content: "")
    let feed = PostThreadFeed(store: PostThreadSourceTests.SharedStore(versions + [repost]))
    let reposted = PostThreadSource()
    reposted.take(try await feed.read(repost.postName))
    #expect(title(reposted) == "Changed" && reposted.openedName == .address(Self.address))

    let linked = PostThreadSource()
    let other = PostThreadFeed(store: PostThreadSourceTests.SharedStore([versions[1]]))
    linked.take(try await other.read(versions[0].postName))
    #expect(linked.thread?.opened.missing == .loading)
    await other.learn([versions[0]])
    linked.take(try await other.read(versions[0].postName))
    #expect(title(linked) == "Changed")
  }

  @Test func anArticleItsAuthorTookBackSaysSo() async throws {
    let store = PostThreadSourceTests.SharedStore([article(100, "First")])
    let feed = PostThreadFeed(store: store)
    let source = PostThreadSource()
    source.take(try await feed.read(.address(Self.address)))
    let deletion = Self.author.sign(createdAt: 200, kind: 5, tags: [["a", Self.address.description]], content: "")
    #expect(source.touches([deletion]))
    store.add([deletion])
    source.take(try await feed.read(.address(Self.address)))
    #expect(source.thread?.opened.missing == .deleted)
  }
}
