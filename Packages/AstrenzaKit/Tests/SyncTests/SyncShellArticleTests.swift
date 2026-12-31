import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import SyncCore
import Testing

@testable import Sync

/// The look-up of an article (NIP-23) by its address, and by the id of one of its versions.
@Suite(.serialized, .hangCap)
struct SyncShellArticleTests {
  typealias Fix = SyncFixtures
  typealias Notes = SyncShellNoteTests

  static let author = TestSigner(label: "shell-article-author")
  static let other = TestSigner(label: "shell-article-other")
  static let address = EventCoordinate(kind: PostKinds.article, pubkey: author.publicKey, identifier: "an-article")

  static func article(_ age: Int64, _ title: String, name: String = "an-article", by signer: TestSigner = author)
    -> Event
  {
    signer.sign(
      createdAt: Fix.now - age, kind: PostKinds.article, tags: [["d", name], ["title", title]], content: "text")
  }

  /// The relay the address names has two versions: the store holds the newer one.
  @Test func anArticleIsFoundByItsAddress() async throws {
    let versions = [Self.article(5_000, "First"), Self.article(1_000, "Changed")]
    let bed = try await Notes.world(onHint: versions)
    let name = PostName.address(Self.address)
    #expect(await Notes.lookUp([name], hints: Notes.hints(name), in: bed) == NoteLookupResult(found: [name]))
    #expect(try bed.store.post(named: name) == versions[1])

    // By the id of the version the store does not keep, the newer one stands for it.
    let old = versions[0].postName
    #expect(await Notes.lookUp([old], hints: Notes.hints(old), in: bed) == NoteLookupResult(found: [old]))
    #expect(try bed.store.event(id: versions[0].id) == nil)
  }

  /// A relay answers with somebody else's article of that name and with another one of this author: neither is what was
  /// asked for.
  @Test func anArticleOfAnotherAuthorOrNameIsRefused() async throws {
    let wrong = [
      Self.article(1_000, "Somebody else's", by: Self.other), Self.article(1_000, "Another", name: "another"),
    ]
    let bed = try await Notes.world(onHint: []) { $0.unaskedEvents = wrong }
    let name = PostName.address(Self.address)
    #expect(await Notes.lookUp([name], hints: Notes.hints(name), in: bed) == NoteLookupResult(notFound: [name]))
    for event in wrong { #expect(try bed.store.event(id: event.id) == nil) }
  }
}
