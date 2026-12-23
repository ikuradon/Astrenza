import NostrCrypto
import NostrTestSupport
import Testing

@testable import NostrKit

/// The NIP-19 example key, public in the specification.
private let exampleNsec = "nsec1vl029mgpspedva04g90vltkh6fvh240zqtv9k0t9af8935ke9laqsnlfe5"
private let exampleNpub = "npub10elfcs4fr0l0r8af98jlmgdh9c8tcxjvz9qkw038js35mp4dma8qzvjptg"
private let exampleHex = "67dea2ed018072d675f5415ecfaed7d2597555e202d85b3d65ea4e58d2d92ffa"

struct SecretKeyTests {
  @Test func readsTheExampleOfNIP19() throws {
    let key = try #require(SecretKey(nsec: exampleNsec))
    #expect(Hex.encode(key.bytes) == exampleHex)
    #expect(try NIP19Entity.npub(key.publicKey).bech32() == exampleNpub)
    #expect(SecretKey(nsec: exampleNsec.uppercased())?.publicKey == key.publicKey)
  }

  private static let otherTexts: [String] = [
    "", exampleHex, exampleNpub, "nostr:\(exampleNsec)", "\(exampleNsec)\n", " \(exampleNsec)",
    "\(exampleNsec.dropLast())6", "\(exampleNsec.dropLast())", "Nsec\(exampleNsec.dropFirst(4))",
  ]

  /// Well-formed, but the wrong length, zero, or past the curve's order.
  private static let otherNumbers: [String] = [
    [UInt8](repeating: 1, count: 31), [UInt8](repeating: 1, count: 33), [UInt8](repeating: 0, count: 32),
    [UInt8](repeating: 0xFF, count: 32),
  ].map { Bech32.encode(hrp: "nsec", data: $0) }

  @Test(arguments: otherTexts + otherNumbers)
  func anythingElseIsNoKey(_ text: String) {
    #expect(SecretKey(nsec: text) == nil)
  }

  @Test func everyOtherDecoderStillRefusesAPrivateKey() {
    #expect(throws: NostrDecodingError.self) { try NIP19Entity(bech32: exampleNsec) }
    #expect(throws: NostrDecodingError.self) { try NostrURI.entity(from: "nostr:" + exampleNsec) }
  }

  @Test func signsADraftAsTheEventItSays() throws {
    let key = TestSigner(label: "secret-key").accountKey
    #expect(key.publicKey == TestSigner(label: "secret-key").publicKey)
    let draft = EventDraft(
      kind: 1, content: "line\nbreak \"quoted\" \u{1} 日本語", tags: [["t", "nostr"], ["p", key.publicKey.hex, ""]],
      createdAt: 1_700_000_000)
    let event = try key.sign(draft)
    #expect(draft.isSigned(as: event, by: key.publicKey))
    #expect(try Event(json: event.rawJSON).verify() == .valid)
    // Fresh randomness: the same event again has the same id and another signature, as valid as the first.
    let again = try key.sign(draft)
    #expect(again.id == event.id && again.sig != event.sig)
    #expect(again.verify() == .valid)
  }

  /// A key that ends up in a log, an error or a crash report says nothing of itself, wherever it is nested.
  @Test func neverShowsItself() throws {
    let key = try #require(SecretKey(nsec: exampleNsec))
    struct Holder { let key: SecretKey }
    var dumped = ""
    dump(Holder(key: key), to: &dumped)
    dump(key, to: &dumped)
    let texts = [
      "\(key)", String(reflecting: key), "\([key])", String(reflecting: Holder(key: key)),
      String(describing: key as Any?), dumped,
    ]
    for text in texts {
      #expect(text.contains("SecretKey(hidden)"))
      #expect(!text.contains(exampleHex.prefix(8)) && !text.contains("103, 222") && !text.contains("nsec"))
    }
    #expect(Mirror(reflecting: key).children.isEmpty)
    #expect(!(key is any Encodable))
  }
}
