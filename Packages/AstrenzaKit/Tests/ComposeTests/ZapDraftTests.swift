import Compose
import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import Testing

struct ZapDraftTests {
  private let author = TestSigner(label: "zap-reader")
  private let relays = [RelayURL("wss://relay.example.com"), RelayURL("wss://relay.example.org")]

  private func request(
    for target: ZapTarget, _ comment: String = "well said"
  ) throws(ComposeRefusal) -> EventDraft {
    try .zapRequest(
      ZapOrder(target, satoshis: 21, comment: comment), lnurl: "lnurl1x", relays: relays, createdAt: 1_700_000_000)
  }

  /// NIP-57's Appendix A and D: one `p`, the post when there is one, and the relays as one tag.
  @Test func namesThePersonThePostAndTheAmount() throws {
    let post = author.sign(createdAt: 1, kind: 1, content: "hello")
    let draft = try request(for: ZapTarget(post: post))
    #expect(draft.kind == 9_734 && draft.content == "well said")
    #expect(
      draft.tags == [
        ["relays", "wss://relay.example.com", "wss://relay.example.org"], ["amount", "21000"], ["lnurl", "lnurl1x"],
        ["p", author.publicKey.hex], ["e", post.id.hex], ["k", "1"],
      ])
    #expect(try request(for: ZapTarget(author.publicKey)).tags.map(\.name) == ["relays", "amount", "lnurl", "p"])
    let article = author.sign(createdAt: 1, kind: 30_023, tags: [["d", "a"]], content: "")
    #expect(try request(for: ZapTarget(post: article)).tags.last == ["a", "30023:\(author.publicKey.hex):a"])
  }

  /// The comment is public in the receipt.
  @Test func refusesAPrivateKeyAndALongText() {
    let key = "nsec1" + String(repeating: "q", count: 58)
    #expect(throws: ComposeRefusal.containsPrivateKey) { try request(for: ZapTarget(author.publicKey), "x \(key)") }
    #expect(throws: ComposeRefusal.tooLong) {
      try request(for: ZapTarget(author.publicKey), String(repeating: "a", count: 281))
    }
  }
}
