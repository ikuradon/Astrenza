import FakeRelay
import NostrKit
import NostrTestSupport
import RelayPoolTestSupport
import StoreCore
import SyncCore
import Testing

@testable import Sync

/// The post a repost carries in itself is taken when no relay has it (decision 0002, "Reposts"), and only the one it
/// names, with everything checked that is checked of a relay's.
@Suite(.serialized, .hangCap)
struct SyncShellEmbeddedTests {
  typealias Fix = SyncFixtures
  typealias Notes = SyncShellNoteTests

  private static let author = Notes.stranger
  private static let post = Notes.target
  private static let reposter = TestSigner(label: "shell-embedded-reposter")

  private static func repost(carrying content: String, author: PublicKey = author.publicKey) -> Event {
    reposter.sign(
      createdAt: Fix.now - 100, kind: 6,
      tags: [["e", post.id.hex, Notes.hint.string], ["p", author.hex]], content: content)
  }

  /// Looks for the post of a stored repost, as the repost's row does.
  private static func lookUp(
    _ repost: Event, post: Event = post, onHint: [Event] = []
  ) async throws -> (result: NoteLookupResult, bed: SyncTestBed) {
    let bed = try await Notes.world(onHint: onHint)
    _ = try bed.store.insert([#require(VerifiedEvent(verifying: repost))], from: nil)
    let named = Repost(event: repost)
    let hints = NoteHints(explicit: [Notes.hint.string], author: named?.targetAuthor, referencing: [repost.id])
    return (await Notes.lookUp([.id(post.id)], hints: [.id(post.id): hints], in: bed), bed)
  }

  @Test func aPostNoRelayHasIsTakenFromItsRepost() async throws {
    let (result, bed) = try await Self.lookUp(Self.repost(carrying: Self.post.json))
    #expect(result == NoteLookupResult(found: [Self.post.postName]))
    #expect(try bed.store.event(id: Self.post.id) == Self.post)
    // No relay is said to have sent it.
    #expect(try bed.store.relays(seen: Self.post.id).isEmpty)
  }

  /// Written by whoever reposts: another text under the same id, a signature that is not the author's, and a valid post
  /// that is not the one named, also one by somebody else than is named.
  @Test func whatIsNotThePostThatIsNamedIsNotTaken() async throws {
    let other = Self.author.sign(createdAt: Fix.now - 40_000, kind: 1, content: "another post")
    let carried = [
      Self.post.json.replacing("the quoted note", with: "never said"),
      Self.post.json.replacing(Self.post.sig.hex, with: other.sig.hex), other.json, "not an event", "",
    ]
    for content in carried {
      let (result, bed) = try await Self.lookUp(Self.repost(carrying: content))
      #expect(result == NoteLookupResult(notFound: [Self.post.postName]), "\(content.prefix(40))")
      let stored = try bed.store.events(matching: Filter(authors: [Self.author.publicKey], kinds: [1]))
      #expect(stored.isEmpty, "\(content.prefix(40))")
    }
    let (result, _) = try await Self.lookUp(Self.repost(carrying: Self.post.json, author: Self.reposter.publicKey))
    #expect(result == NoteLookupResult(notFound: [Self.post.postName]))
  }

  @Test func whatItsAuthorTookBackOrKeepsIsNotTaken() async throws {
    let deletion = Self.author.sign(
      createdAt: Fix.now - 10, kind: 5, tags: [["e", Self.post.id.hex]], content: "")
    let (deleted, _) = try await Self.lookUp(Self.repost(carrying: Self.post.json), onHint: [deletion])
    #expect(deleted == NoteLookupResult(notFound: [Self.post.postName]))
    let tags: [NostrKit.Tag] = [["-"], ["expiration", "\(Fix.now - 1)"]]
    for tag in tags {
      let post = Self.author.sign(createdAt: Fix.now - 50_000, kind: 1, tags: [tag], content: "not for everybody")
      let repost = Self.reposter.sign(
        createdAt: Fix.now - 100, kind: 6, tags: [["e", post.id.hex], ["p", Self.author.publicKey.hex]],
        content: post.json)
      let (result, _) = try await Self.lookUp(repost, post: post)
      #expect(result == NoteLookupResult(notFound: [post.postName]), "\(tag)")
    }
  }
}

extension Event {
  fileprivate var json: String { String(bytes: rawJSON, encoding: .utf8) ?? "" }
}
