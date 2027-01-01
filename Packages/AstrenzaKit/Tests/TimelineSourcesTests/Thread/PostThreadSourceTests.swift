import HomeTimeline
import NostrKit
import NostrTestSupport
import RelayCore
import ResolverCore
import StoreCore
import SyncCore
import Synchronization
import Testing

@testable import TimelineSources

/// A post's detail from the store (`PostThreadFeed`, `PostThreadSource`).
@MainActor
struct PostThreadSourceTests {
  nonisolated static let alice = TestSigner(label: "detail-alice")
  nonisolated static let bob = TestSigner(label: "detail-bob")

  /// A store two actors may read and a test adds to.
  final class SharedStore: EventStore, Sendable {
    private let store = Mutex(InMemoryStore())

    init(_ events: [Event]) { add(events) }

    func add(_ events: [Event]) {
      let verified = events.compactMap(VerifiedEvent.init(verifying:))
      store.withLock { _ = $0.insert(verified, from: nil) }
    }

    func insert(_ events: [VerifiedEvent], from relay: RelayURL?) throws -> InsertResult { InsertResult() }
    func events(matching filter: Filter) throws -> [Event] { store.withLock { $0.events(matching: filter) } }
    func event(id: EventID) throws -> Event? { store.withLock { $0.event(id: id) } }
    func relays(seen id: EventID) throws -> Set<RelayURL> { [] }
  }

  private func note(_ second: Int64, _ tags: [NostrKit.Tag] = [], by signer: TestSigner = alice) -> Event {
    signer.sign(createdAt: second, kind: 1, tags: tags, content: "note \(second)")
  }

  private func reply(_ second: Int64, to parent: Event, root: Event) -> Event {
    note(second, [["e", root.id.hex, "", "root"], ["e", parent.id.hex, "", "reply"]], by: Self.bob)
  }

  /// Opened in the middle of a conversation, the replies to its replies name the start and the reply they answer, never
  /// the opened post: they are read all the same, and other branches are not.
  @Test func theStoredConversationIsReadAroundAPostInItsMiddle() async throws {
    let root = note(100)
    let opened = reply(200, to: root, root: root)
    let answer = reply(300, to: opened, root: root)
    let nested = reply(400, to: answer, root: root)
    let elsewhere = reply(500, to: root, root: root)
    let profile = Self.bob.sign(createdAt: 10, kind: 0, content: #"{"name":"Bob"}"#)
    let feed = PostThreadFeed(store: SharedStore([root, opened, answer, nested, elsewhere, profile]))
    let source = PostThreadSource()
    source.take(try await feed.read(opened.postName))
    let thread = try #require(source.thread)
    #expect(thread.parents.map(\.id) == [root.id])
    #expect(thread.replies.map(\.id) == [answer.id, nested.id])
    #expect(source.post(nested.id)?.profile?.name == "Bob")
    #expect(source.openedAuthor == Self.bob.publicKey)
  }

  /// A picture post opened from a card has a page of its own, and stands above what answers it.
  @Test func aPicturePostHasAPageAndAPlaceInAConversation() async throws {
    let picture = Self.bob.sign(
      createdAt: 100, kind: 20, tags: [["title", "The harbour"], ["imeta", "url https://media.example.com/a.jpg"]],
      content: "")
    let answer = note(200, [["e", picture.id.hex]])
    let feed = PostThreadFeed(store: SharedStore([picture, answer]))
    let source = PostThreadSource()
    source.take(try await feed.read(picture.postName))
    #expect(source.post(picture.id)?.text == "The harbour" && source.thread?.replies.map(\.id) == [answer.id])
    let above = PostThreadSource()
    above.take(try await feed.read(answer.postName))
    #expect(above.thread?.parents.map(\.id) == [picture.id] && above.post(picture.id)?.text == "The harbour")
  }

  /// Some clients name a quoted post with a plain `e` tag, so the quote is no reply; an answer to it that names the
  /// quoted post as its start shows below it, and nothing waits for the stored quote.
  @Test func anAnswerToAStoredQuoteOfThePostShowsAsItsReply() async throws {
    let opened = note(100)
    let quote = note(200, [["e", opened.id.hex], ["q", opened.id.hex]], by: Self.bob)
    let answer = reply(300, to: quote, root: opened)
    let source = PostThreadSource()
    source.take(try await PostThreadFeed(store: SharedStore([opened, quote, answer])).read(opened.postName))
    #expect(source.thread?.replies.map(\.id) == [answer.id])
    #expect(source.thread?.replies.first?.saysWhom == true)
    #expect(source.thread?.wanted.isEmpty == true)
  }

  /// Opened in the middle, a stored reply whose parent is not stored names only the start. Its parent is looked for, and
  /// both show once that one leads here; a batch with it changes the conversation. A stored branch beside the opened post
  /// is left out.
  @Test func aGapBelowAPostInTheMiddleClosesWhenItsPostArrives() async throws {
    let root = note(100)
    let opened = reply(200, to: root, root: root)
    let gone = reply(300, to: opened, root: root)
    let silent = reply(400, to: gone, root: root)
    let onlyParent = note(500, [["e", silent.id.hex, "", "reply"]])
    let beside = reply(600, to: root, root: root)
    let underBeside = reply(700, to: beside, root: root)
    let store = SharedStore([root, opened, silent, onlyParent, beside, underBeside])
    let feed = PostThreadFeed(store: store)
    let source = PostThreadSource()
    source.take(try await feed.read(opened.postName))
    #expect(source.thread?.replies.isEmpty == true)
    #expect(source.thread?.wantedInOrder == [gone.id])
    #expect(source.touches([reply(800, to: silent, root: root)]))
    #expect(source.touches([gone]))
    store.add([gone])
    source.take(try await feed.read(opened.postName))
    #expect(source.thread?.replies.map(\.id) == [gone.id, silent.id, onlyParent.id])
    #expect(source.thread?.wanted.isEmpty == true)
  }

  /// The store gives the newest notes first and the list begins with the oldest: a list that is cut keeps its top.
  @Test func aLongConversationKeepsItsOldestReplies() async throws {
    let opened = note(100)
    let replies = (0..<50).map { reply(200 + Int64($0), to: opened, root: opened) }
    let feed = PostThreadFeed(store: SharedStore([opened] + replies))
    let source = PostThreadSource()
    source.take(try await feed.read(opened.postName, limit: 20))
    #expect(source.thread?.replies.map(\.id) == replies.prefix(20).map(\.id) && source.thread?.isCut == true)
    source.take(try await feed.read(opened.postName, limit: 60))
    #expect(source.thread?.replies.count == 50 && source.thread?.isCut == false)
  }

  @Test func aRepostOpensThePostItReposts() async throws {
    let original = note(100)
    let answer = reply(300, to: original, root: original)
    let repost = Self.bob.sign(createdAt: 200, kind: 6, tags: [["e", original.id.hex]], content: "")
    let feed = PostThreadFeed(store: SharedStore([original, answer, repost]))
    let source = PostThreadSource()
    source.take(try await feed.read(repost.postName))
    #expect(source.thread?.opened.id == original.id && source.thread?.opened.missing == nil)
    #expect(source.thread?.replies.map(\.id) == [answer.id])
  }

  /// What the relays bring later takes its place: a missing parent, a reply, a deletion. A batch about other posts
  /// reads nothing.
  @Test func batchesOfThisConversationChangeItAndOthersDoNot() async throws {
    let root = note(100)
    let opened = reply(200, to: root, root: root)
    let store = SharedStore([opened])
    let feed = PostThreadFeed(store: store)
    let source = PostThreadSource()
    source.take(try await feed.read(opened.postName))
    #expect(source.thread?.parents.map(\.missing) == [.loading])
    source.lookupEnded(NoteLookupResult(notFound: [root.postName]))
    #expect(source.thread?.parents.map(\.missing) == [.notFound])

    #expect(!source.touches([note(900), reply(901, to: note(900), root: note(900))]))
    let answer = reply(300, to: opened, root: root)
    for batch in [[root], [answer]] {
      #expect(source.touches(batch))
      store.add(batch)
      source.take(try await feed.read(opened.postName))
    }
    #expect(source.thread?.parents.map(\.id) == [root.id] && source.thread?.parents.first?.missing == nil)
    #expect(source.thread?.replies.map(\.id) == [answer.id])

    let deletion = Self.bob.sign(createdAt: 400, kind: 5, tags: [["e", answer.id.hex]], content: "")
    #expect(source.touches([deletion]))
    store.add([deletion])
    source.take(try await feed.read(opened.postName))
    #expect(source.thread?.replies.isEmpty == true)
  }

  /// A post taken back before a relay had it leaves the store without a trace: its open detail says that it was deleted,
  /// also after a pull asked the relays for it.
  @Test func aPostTakenBackBeforeItWasSentSaysItWasDeleted() async throws {
    let opened = note(100)
    let source = PostThreadSource()
    source.take(try await PostThreadFeed(store: SharedStore([opened])).read(opened.postName))
    let deletion = Self.alice.sign(createdAt: 200, kind: 5, tags: [["e", opened.id.hex]], content: "")
    #expect(source.touches([deletion]))
    source.noteDeletions(in: [deletion])
    let after = PostThreadFeed(store: SharedStore([]))
    _ = try await after.read(opened.postName)
    source.take(try await after.read(opened.postName))
    #expect(source.thread?.opened.missing == .deleted)
    source.lookupBegan([opened.id])
    source.lookupEnded(NoteLookupResult(notFound: [opened.postName]))
    #expect(source.thread?.opened.missing == .deleted)
  }

  /// A person a post's text mentions is named once their profile is stored, as in Home.
  @Test func aMentionedPersonsNameArrives() async throws {
    let uri = try NostrURI.uri(for: .npub(Self.bob.publicKey))
    let opened = Self.alice.sign(createdAt: 100, kind: 1, content: "Thanks \(uri)")
    let store = SharedStore([opened])
    let feed = PostThreadFeed(store: store)
    let source = PostThreadSource()
    source.take(try await feed.read(opened.postName))
    #expect(source.post(opened.id)?.mentionNames.isEmpty == true)
    let profile = Self.bob.sign(createdAt: 200, kind: 0, content: #"{"name":"Bob"}"#)
    #expect(source.touches([profile]))
    store.add([profile])
    source.take(try await feed.read(opened.postName))
    #expect(source.post(opened.id)?.mentionNames == [Self.bob.publicKey: "Bob"])
  }

  /// The opened post's content warning is taken off by its tap, and only then its pictures are asked for.
  @Test func theOpenedPostsWarningGoesWithItsTap() async throws {
    let picture = "https://media.example.com/picture.jpg"
    let covered = Self.alice.sign(
      createdAt: 100, kind: 1, tags: [["content-warning", "spoiler"]], content: "hidden \(picture)")
    let feed = PostThreadFeed(store: SharedStore([covered]))
    let source = PostThreadSource()
    source.take(try await feed.read(covered.postName))
    let wants = { source.post(covered.id)?.resolveJobs(ready: { _, _ in false }, loadable: { _ in true }) ?? [] }
    #expect(source.post(covered.id)?.isCovered == true)
    #expect(!wants().contains(.image(picture, .media)))
    source.perform(.revealPost(covered.id))
    #expect(source.post(covered.id)?.isCovered == false)
    #expect(wants().contains(.image(picture, .media)))
    source.take(try await feed.read(covered.postName))
    #expect(source.post(covered.id)?.isCovered == false, "reading the store again covered it")
  }

  // MARK: Mutes

  private func mutes(_ people: TestSigner..., version: Int = 1) -> MuteRules {
    MuteRules(
      people.map { MuteItem(kind: .person, value: $0.publicKey.hex) }, account: nil, at: 0, version: version)
  }

  /// A muted reply keeps its place, since others may answer it. The post the detail was opened for shows, muted or not.
  @Test func aMutedPostCollapsesInAConversationUntilATapShowsIt() async throws {
    let opened = note(100)
    let answer = reply(200, to: opened, root: opened)
    let feed = PostThreadFeed(store: SharedStore([opened, answer]))
    let source = PostThreadSource(mutes: mutes(Self.alice, Self.bob))
    source.take(try await feed.read(opened.postName, mutes: source.mutes))
    #expect(source.post(opened.id)?.mute == HomeMute.none)
    #expect(source.post(answer.id)?.mute == .collapsed)
    source.perform(.revealPost(answer.id))
    #expect(source.post(answer.id)?.mute == .revealed)
    // The next read of the conversation does not close it again.
    source.take(try await feed.read(opened.postName, mutes: source.mutes))
    #expect(source.post(answer.id)?.mute == .revealed)
  }

  @Test func aNewMuteDimsAReplyAndThePullCollapsesIt() async throws {
    let opened = note(100)
    let answer = reply(200, to: opened, root: opened)
    let feed = PostThreadFeed(store: SharedStore([opened, answer]))
    let source = PostThreadSource()
    source.take(try await feed.read(opened.postName))
    source.setMutes(mutes(Self.bob))
    source.take(try await feed.read(opened.postName, mutes: source.mutes))
    #expect(source.post(answer.id)?.mute == .dimmed)
    source.settleMutes()
    #expect(source.post(answer.id)?.mute == .collapsed)
    source.setMutes(mutes(version: 2))
    source.take(try await feed.read(opened.postName, mutes: source.mutes))
    source.settleMutes()
    #expect(source.post(answer.id)?.mute == HomeMute.none)
  }
}
