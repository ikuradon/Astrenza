import NostrKit
import Testing

@testable import NostrCrypto

struct EventVerificationTests {
  static let pubkey = String(repeating: "a1", count: 32)

  /// The expected id is SHA-256 over the serialization written out by hand, computed independently (Python
  /// `hashlib.sha256`): `[0,"a1…a1",1700000000,1,[["t","x"]],"hello\n\"日本<U+0001>"]` with `\n` and `\"` escaped
  /// and U+0001 verbatim.
  @Test func idOfSyntheticFields() throws {
    let id = EventVerifier.id(
      pubkey: try #require(PublicKey(hex: Self.pubkey)), createdAt: 1_700_000_000, kind: 1, tags: [["t", "x"]],
      content: "hello\n\"日本\u{1}")
    #expect(id.hex == "ad6bff42274023e9415bd405b8f27670c490a4d6f23526e0bf286bc31c83cd3e")
  }

  @Test func wrongIdIsAMismatch() throws {
    let event = Event(
      id: try #require(EventID(hex: String(repeating: "00", count: 32))),
      pubkey: try #require(PublicKey(hex: Self.pubkey)), createdAt: 1_700_000_000, kind: 1, tags: [["t", "x"]],
      content: "hello\n\"日本\u{1}", sig: try #require(Signature(hex: String(repeating: "5e", count: 64))))
    #expect(
      event.verify()
        == .idMismatch(
          computed: try #require(EventID(hex: "ad6bff42274023e9415bd405b8f27670c490a4d6f23526e0bf286bc31c83cd3e"))))
    #expect(!event.verify().isValid)
  }

  @Test func rightIdWithBadSignatureIsInvalid() throws {
    let event = Event(
      id: try #require(EventID(hex: "ad6bff42274023e9415bd405b8f27670c490a4d6f23526e0bf286bc31c83cd3e")),
      pubkey: try #require(PublicKey(hex: Self.pubkey)), createdAt: 1_700_000_000, kind: 1, tags: [["t", "x"]],
      content: "hello\n\"日本\u{1}", sig: try #require(Signature(hex: String(repeating: "5e", count: 64))))
    #expect(event.verify() == .invalidSignature)
    #expect(EventVerifier.verify([event, event]) == [.invalidSignature, .invalidSignature])
    #expect(EventVerifier.verify([]).isEmpty)
  }
}
