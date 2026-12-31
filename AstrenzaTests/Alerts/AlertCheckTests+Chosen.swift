import AlertCore
import FakeRelay
import Foundation
import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import Store
import StoreCore
import Testing

@testable import Astrenza

/// New posts of chosen people (docs/spec.md, "Notifications").
extension AlertCheckTests {
  private func choose(
    for account: TestSigner, in backend: LiveAccountBackend, _ change: (inout AlertChoices) -> Void
  ) {
    AlertBooks(backend: backend).change(account.publicKey, at: now) { book in
      var choices = book.choices
      change(&choices)
      book.choose(choices, at: now - 3_600)
    }
  }

  /// Alice does not follow Carol, and Carol's list names none of the relays Alice reads on.
  @Test func newPostsAreAlsoLookedForWhereTheirWriterWrites() async throws {
    let files = LiveAccountBackendTests()
    defer { files.cleanUp() }
    let post = carol.sign(createdAt: now - 60, kind: 1, content: "news of mine")
    let answer = carol.sign(createdAt: now - 50, kind: 1, tags: [["e", post.id.hex, "", "root"]], content: "and more")
    let (own, theirs) = (Self.relay("own"), Self.relay("theirs", [post, answer]))
    let network = AnsweringRelays([own, theirs])
    let backend = try backend(files, network)
    try add(alice, reading: [own], to: backend)
    let list = carol.sign(
      createdAt: now - 9_000, kind: 10_002, tags: [["r", theirs.config.url.string, "write"]], content: "")
    _ = try backend.store(for: alice.publicKey).insert([try #require(VerifiedEvent(verifying: list))], from: nil)
    choose(for: alice, in: backend) { ($0.kinds, $0.from, $0.people) = ([], .follows, [carol.publicKey]) }
    #expect(await look(backend).map(\.events) == [[post.id]])
    #expect(network.opened == [own.config.url, theirs.config.url])
  }
}
