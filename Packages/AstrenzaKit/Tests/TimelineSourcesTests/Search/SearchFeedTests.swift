import Foundation
import HomeTimeline
import NostrKit
import NostrTestSupport
import StoreCore
import Testing

@testable import TimelineSources

/// What a search finds in the store, and what its screen keeps of it (docs/spec.md, "Search and hashtags").
@MainActor @Suite(.hangCap)
struct SearchFeedTests {
  typealias Store = PostThreadSourceTests.SharedStore
  nonisolated static let me = TestSigner(label: "search-me")
  nonisolated static let alice = TestSigner(label: "search-alice")
  nonisolated static let bob = TestSigner(label: "search-bob")
  nonisolated static let carol = TestSigner(label: "search-carol")

  static func note(_ second: Int64, _ text: String, by author: TestSigner = alice) -> Event {
    author.sign(createdAt: second, kind: 1, content: text)
  }

  static func profile(_ second: Int64, _ content: String, by author: TestSigner) -> Event {
    author.sign(createdAt: second, kind: 0, content: content)
  }

  static func words(_ text: String) throws -> SearchWords { try #require(SearchWords(text)) }

  // MARK: People

  /// By name, display name or address, without case or width; the followed first, then whose name begins so.
  @Test func peopleAreFoundByWhatTheyAreCalled() async throws {
    let feed = SearchFeed(
      store: Store([
        Self.profile(100, #"{"name":"old name"}"#, by: Self.alice),
        Self.profile(200, #"{"name":"al","display_name":"Ａｌｉｃｅ Example"}"#, by: Self.alice),
        Self.profile(100, #"{"name":"not alice"}"#, by: Self.bob),
        Self.profile(100, #"{"name":"carol","nip05":"alice@example.com"}"#, by: Self.carol),
      ]))
    func found(_ text: String, follows: Set<PublicKey> = []) async throws -> [PublicKey] {
      try await feed.people(Self.words(text), follows: follows).map(\.id)
    }
    #expect(Set(try await found("ALICE").prefix(2)) == [Self.alice.publicKey, Self.carol.publicKey])
    #expect(try await found("alice", follows: [Self.bob.publicKey]).first == Self.bob.publicKey)
    #expect(Set(try await found("@alice exam")) == [Self.alice.publicKey, Self.carol.publicKey])
    #expect(try await found("old").isEmpty, "a newer profile replaced it")

    await feed.learn([Self.profile(300, #"{"name":"dora"}"#, by: Self.carol)])
    #expect(try await found("dora") == [Self.carol.publicKey])
    #expect(try await found("example.com").isEmpty)
  }

  /// By the name the user gave them too, and then also somebody nothing is stored of.
  @Test func peopleAreFoundByTheNameTheUserGaveThem() async throws {
    let feed = SearchFeed(store: Store([Self.profile(100, #"{"name":"bob"}"#, by: Self.bob)]))
    var petnames = Petnames()
    petnames.give("Harbour master", to: Self.bob.publicKey)
    petnames.give("Harbour cat", to: Self.carol.publicKey)
    let source = SearchSource()
    source.setPetnames(petnames)
    source.show(people: try await feed.people(Self.words("harbour"), follows: [], petnames: petnames))
    #expect(source.people.map { $0.profile.name } == ["Harbour cat", "Harbour master"])
    #expect(try await feed.people(Self.words("bob"), follows: [], petnames: petnames).count == 1)
    source.setPetnames(.none)
    #expect(source.people.map { $0.profile.name } == ["bob"])
  }

  // MARK: Posts

  /// Posts that hold every word, newest first, page by page over the steps the store is read in, each once.
  @Test func postsAreFoundThroughTheWholeStore() async throws {
    let far = SearchFeed.step * 2 + 40
    var events = (0..<far).map { Self.note(Int64(10_000 - $0), "synthetic post \($0)") }
    let matching = (0..<30).map { Self.note(Int64(2_000 - $0), "Tea in KYOTO, no. \($0)", by: Self.bob) }
    events +=
      matching + [Self.note(20_000, "Kyoto alone"), Self.bob.sign(createdAt: 20_001, kind: 7, content: "tea kyoto")]
    let feed = SearchFeed(store: Store(events))
    let first = try await feed.posts(Self.words("kyoto tea"))
    #expect(first.page.events == Array(matching.prefix(SearchFeed.pageLimit)))
    let next = try #require(first.next)
    let second = try await feed.posts(Self.words("kyoto tea"), below: next)
    #expect(second.page.events == Array(matching.dropFirst(SearchFeed.pageLimit)))
    #expect(second.next == nil)
  }

  /// A read ends after a few steps with what it found, and the next one goes on from there: nobody waits for the whole
  /// store to see the first posts.
  @Test func aFewPostsComeBeforeTheWholeStoreIsRead() async throws {
    let far = SearchFeed.step * SearchFeed.stepLimit
    let first = Self.note(20_000, "tea now")
    let last = Self.note(100, "tea long ago")
    let feed = SearchFeed(
      store: Store([first] + (0..<far).map { Self.note(Int64(10_000 - $0), "synthetic post \($0)") } + [last]))
    let found = try await feed.posts(Self.words("tea"))
    #expect(found.page.events == [first])
    let next: TimelineCursor = try #require(found.next)
    let rest = try await feed.posts(Self.words("tea"), below: next, limit: 19)
    #expect(rest.page.events == [last] && rest.next == nil)
  }

  /// Neither what the account muted nor what its author deleted shows, wherever it was found.
  @Test func mutedAndDeletedPostsAreLeftOut() async throws {
    let posts = [
      Self.note(400, "word from somebody muted", by: Self.bob), Self.note(300, "word with spoiler"),
      Self.note(200, "word taken back"), Self.note(100, "word that stays"),
    ]
    let deletion = Self.alice.sign(createdAt: 500, kind: 5, tags: [["e", posts[2].id.hex]], content: "")
    let rules = MuteRules(
      [MuteItem(kind: .person, value: Self.bob.publicKey.hex), MuteItem(kind: .word, value: "spoiler")],
      account: Self.me.publicKey, at: 0, version: 1)
    let feed = SearchFeed(store: Store(posts + [deletion]), mutes: rules)
    #expect(try await feed.posts(Self.words("word")).page.events == [posts[3]])
    #expect(try await feed.shown(posts).events == [posts[3]], "a relay's finds")
  }

  /// Relays' finds stay in the order they came, a later relay's below, a post listed already only once; what is muted
  /// afterwards dims where it is.
  @Test func laterFindsAppend() async throws {
    let posts = (1...4).map { Self.note(Int64($0) * 100, "word \($0)", by: $0 == 2 ? Self.bob : Self.alice) }
    let feed = SearchFeed(store: Store(posts))
    let source = SearchSource()
    source.append(stored: try await feed.shown([posts[3]]))
    source.append(found: try await feed.shown([posts[0], posts[3], posts[1]]))
    source.append(found: try await feed.shown([posts[2], posts[0]]))
    #expect(source.stored == [posts[3].id])
    #expect(source.found == [posts[0], posts[1], posts[2]].map(\.id))

    source.setMutes(
      MuteRules(
        [MuteItem(kind: .person, value: Self.bob.publicKey.hex)], account: Self.me.publicKey, at: 0, version: 1))
    source.receive(try await feed.judge(source.muteRequest))
    #expect(source.post(posts[1].id)?.mute == .dimmed)
    #expect(source.post(posts[0].id)?.mute == HomeMute.none)

    source.clear()
    #expect(source.found.isEmpty && source.post(posts[0].id) == nil)
  }

  /// A search is one list: what a relay finds folds when a post of this device says the same, and of two finds the
  /// lower one does, whichever is older.
  @Test func whatLooksLikeSpamFoldsWhereverItWasFound() async throws {
    let texts = ["Lamps", "Chairs"].map { String(repeating: "\($0) for everybody, today! ", count: 5) }
    let stored = [Self.note(400, texts[0]), Self.note(300, texts[0], by: Self.bob)]
    let finds = [
      Self.note(100, texts[1]), Self.note(200, texts[1], by: Self.bob), Self.note(50, texts[0], by: Self.carol),
      Self.note(40, texts[1], by: Self.me),
    ]
    let feed = SearchFeed(store: Store(stored + finds))
    await feed.fold(by: SpamRules(known: [Self.me.publicKey]))
    let source = SearchSource()
    source.append(stored: try await feed.posts(Self.words("lamps"), limit: 2).page)
    source.append(found: try await feed.shown(finds))
    func shown(_ posts: [EventID]) -> [HomeMute] { posts.compactMap { source.post($0)?.mute } }
    #expect(shown(source.stored) == [.none, .folded(.repeatedText)])
    #expect(source.found == finds.map(\.id))
    #expect(shown(source.found) == [.none, .folded(.repeatedText), .folded(.repeatedText), .none])
    source.perform(.revealPost(stored[1].id))
    #expect(shown(source.stored) == [.none, .revealed])
  }

  // MARK: A hashtag's list

  /// The stored posts with the tag as NIP-24 has it written, whoever wrote them; no other post of a page or a batch.
  @Test func aHashtagListsItsPosts() async throws {
    let tagged = Self.alice.sign(createdAt: 300, kind: 1, tags: [["t", "nostr"]], content: "about #Nostr")
    let other = Self.bob.sign(createdAt: 200, kind: 1, tags: [["t", "other"]], content: "about #other")
    let subject = PostListSubject.hashtag("nostr")
    let feed = ProfileFeed(store: Store([tagged, other]), subject: subject)
    let page = try await feed.posts(since: nil)
    #expect(page.events == [tagged])
    #expect(subject.holds(tagged) && !subject.holds(other))
    let source = HomeTimelineSource(hashtag: "nostr", host: .manual())
    source.start(page.events, context: page.context, cut: false, muted: page.muted)
    source.tick(now: 1)
    #expect(source.rows.map(\.id) == [HomeTimelineSource.rowID(tagged.id), HomeTimelineSource.gapRowID])
  }

  /// Whoever opens a muted hashtag came to look at it: its posts are there, each as one line.
  @Test func aMutedHashtagStillOpens() async throws {
    let tagged = Self.alice.sign(createdAt: 300, kind: 1, tags: [["t", "nostr"]], content: "about #Nostr")
    let rules = MuteRules(
      [MuteItem(kind: .hashtag, value: "Nostr")], account: Self.me.publicKey, at: 0, version: 1)
    let page = try await ProfileFeed(store: Store([tagged]), subject: .hashtag("nostr"), mutes: rules).posts(since: nil)
    let source = HomeTimelineSource(hashtag: "nostr", mutes: rules, host: .manual())
    source.start(page.events, context: page.context, cut: false, muted: page.muted)
    source.tick(now: 1)
    guard case .post(let post)? = source.rows.first?.content else {
      Issue.record("no post")
      return
    }
    #expect(post.mute == .collapsed)
  }
}
