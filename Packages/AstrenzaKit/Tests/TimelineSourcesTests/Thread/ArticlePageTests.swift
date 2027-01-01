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

  /// A link may name the article by the id of a version: the page takes the next one all the same.
  @Test func openedByTheIdOfAVersionItTakesTheNextOne() async throws {
    let versions = [article(100, "First"), article(300, "Changed")]
    let store = PostThreadSourceTests.SharedStore([versions[0]])
    let feed = PostThreadFeed(store: store)
    let source = PostThreadSource()
    source.take(try await feed.read(versions[0].postName))
    let place = source.thread?.opened.id
    #expect(title(source) == "First" && source.openedName == .address(Self.address))
    #expect(source.touches([versions[1]]))
    store.add([versions[1]])
    source.take(try await feed.read(versions[0].postName))
    #expect(title(source) == "Changed" && source.openedName == .address(Self.address))
    #expect(source.thread?.opened.id == place && source.thread?.opened.missing == nil)
  }

  /// The article above an opened answer, which names one version of it: it stays there when its author changes it, and
  /// shows when the store never had that version, once a relay sent it.
  @Test func anArticleStaysAboveItsAnswer() async throws {
    let versions = [article(100, "First"), article(300, "Changed")]
    let answer = Self.reader.sign(
      createdAt: 200, kind: 1, tags: [["e", versions[0].id.hex, "", "root"]], content: "an answer")
    func above(_ source: PostThreadSource) -> [String?] {
      source.thread?.parents.map { $0.missing.map { "\($0)" } ?? source.post($0.id)?.article?.title } ?? []
    }
    let store = PostThreadSourceTests.SharedStore([versions[0], answer])
    let (feed, source) = (PostThreadFeed(store: store), PostThreadSource())
    source.take(try await feed.read(answer.postName))
    #expect(above(source) == ["First"])
    #expect(source.touches([versions[1]]))
    store.add([versions[1]])
    source.take(try await feed.read(answer.postName))
    #expect(above(source) == ["Changed"])
    let deletion = Self.author.sign(createdAt: 400, kind: 5, tags: [["a", Self.address.description]], content: "")
    #expect(source.touches([deletion]))
    store.add([deletion])
    source.take(try await feed.read(answer.postName))
    #expect(above(source) == ["deleted"])

    let (other, late) = (
      PostThreadFeed(store: PostThreadSourceTests.SharedStore([versions[1], answer])), PostThreadSource()
    )
    late.take(try await other.read(answer.postName))
    #expect(above(late) == ["loading"] && late.touches([versions[0]]))
    await other.learn([versions[1], versions[0]])
    late.lookupEnded(NoteLookupResult(found: [versions[0].postName]))
    late.take(try await other.read(answer.postName))
    #expect(above(late) == ["Changed"])
  }

  /// Once the page took a newer version, a tap on an emoji reacts to that one, as the heart does, and the chip says so.
  /// A reaction to the version before is taken back there.
  @Test func aReactionGoesToTheVersionThatShows() async throws {
    let me = TestSigner(label: "article-page-me")
    let versions = [article(100, "First"), article(300, "Changed")]
    func reaction(by signer: TestSigner, to version: Event, _ emoji: String) -> Event {
      signer.sign(createdAt: 400, kind: 7, tags: [["e", version.id.hex]], content: emoji)
    }
    let store = PostThreadSourceTests.SharedStore([versions[0], reaction(by: Self.reader, to: versions[0], "🎉")])
    let (feed, own) = (PostThreadFeed(store: store), OwnActivityModel(account: me.publicKey))
    let source = PostThreadSource(own: own)
    func read() async throws {
      source.take(try await feed.readReactions(to: .address(Self.address)))
      source.take(try await feed.read(.address(Self.address)))
    }
    func chips() -> [PostThreadReactions.Chip] {
      (source.thread?.opened.id).map { source.reactions.shown(on: $0).chips } ?? []
    }
    try await read()
    own.apply([reaction(by: me, to: versions[0], "🔥")])
    #expect(chips().map(\.posts) == [[versions[0].id], [versions[0].id]])
    store.add([versions[1]])
    try await read()
    #expect(chips().map(\.isOwn) == [false, true])
    #expect(chips().map(\.posts) == [[versions[1].id], [versions[0].id]])
    own.apply([reaction(by: me, to: versions[1], "🎉")])
    #expect(chips().map(\.isOwn) == [true, true] && chips().map(\.count) == [2, 1])
    #expect(chips().first?.posts == [versions[1].id])
    let party = try #require(chips().first?.emoji)
    let people = try #require(source.thread.map { source.reactions.people(of: .reaction(party), on: $0.opened.id) })
    #expect(people == [me.publicKey, Self.reader.publicKey])
  }
}
