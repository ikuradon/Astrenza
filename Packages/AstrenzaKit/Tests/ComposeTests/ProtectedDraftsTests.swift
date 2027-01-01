import Compose
import NostrCrypto
import NostrKit
import NostrTestSupport
import Testing

/// Protected posts (NIP-70; docs/spec.md, "Protected posts").
struct ProtectedDraftsTests {
  private let me = TestSigner(label: "protected-me")
  private let alice = TestSigner(label: "protected-alice").publicKey

  /// Nobody was told of it, so nobody hears of it when it goes.
  @Test func theDeletionOfAProtectedPostNamesNobody() throws {
    let post = me.sign(createdAt: 100, kind: 1, tags: [["p", alice.hex], ["-"]], content: "for my own relays")
    let deletion = try EventDraft.deletion(of: [post], by: me.publicKey, createdAt: 200)
    #expect(deletion.tags == [["e", post.id.hex], ["k", "1"]])
  }
}
