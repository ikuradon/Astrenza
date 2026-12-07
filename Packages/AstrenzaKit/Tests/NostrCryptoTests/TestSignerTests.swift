import NostrKit
import NostrTestSupport
import Testing

@testable import NostrCrypto

struct TestSignerTests {
  /// The signer reproduces every BIP-340 signing vector (the rows that have a secret key, including the messages of
  /// 0, 1, 17 and 100 bytes).
  @Test(arguments: BIP340Vector.all.filter { $0.secretKey != nil })
  func signingVectors(_ vector: BIP340Vector) throws {
    let secretKey = try #require(vector.secretKey)
    let auxRand = try #require(vector.auxRand)
    #expect(try TestSigner.publicKey(secretKey: secretKey) == vector.publicKey)
    #expect(try TestSigner.sign(message: vector.message, secretKey: secretKey, auxRand: auxRand) == vector.signature)
  }

  @Test func signingVectorCount() {
    #expect(BIP340Vector.all.filter { $0.secretKey != nil }.count == 8)
  }

  @Test func keysAreDeterministicPerLabel() {
    #expect(TestSigner(label: "alice").publicKey == TestSigner(label: "alice").publicKey)
    #expect(TestSigner(label: "alice").publicKey != TestSigner(label: "bob").publicKey)
    let signer = TestSigner(label: "alice")
    let first = signer.sign(createdAt: 1, kind: 1, content: "x")
    #expect(first == signer.sign(createdAt: 1, kind: 1, content: "x"))
  }

  static let contents = [
    "", "hello", "line\nbreak\r\n\ttab \"q\" \\ \u{8}\u{C}", "nul \u{0} soh \u{1} us \u{1F} del \u{7F}",
    "日本語 👩‍👩‍👧 e\u{301} \u{2028}\u{2029} \u{FEFF}", String(repeating: "long ", count: 3000),
  ]

  @Test(arguments: contents)
  func signedEventsVerifyAndSurviveDecoding(_ content: String) throws {
    let signer = TestSigner(label: "round-trip")
    let event = signer.sign(
      createdAt: 1_700_000_000, kind: 1,
      tags: [["e", String(repeating: "0a", count: 32), "wss://relay.example.com", "root"], ["t", content], []],
      content: content)
    #expect(event.verify() == .valid)
    let decoded = try Event(json: event.rawJSON)
    #expect(decoded == event)
    #expect(decoded.verify() == .valid)
    let message = try RelayMessage(json: RelayMessage.event(subscriptionID: "s", event: event).encoded())
    guard case .event(_, let received) = message else {
      Issue.record("not an event")
      return
    }
    #expect(received.verify() == .valid)
  }

  @Test func tamperingIsDetected() throws {
    let alice = TestSigner(label: "alice")
    let event = alice.sign(createdAt: 1_700_000_000, kind: 1, tags: [["t", "x"]], content: "original")

    func rebuilt(
      id: EventID? = nil, pubkey: PublicKey? = nil, createdAt: Int64? = nil, kind: Int? = nil,
      tags: [NostrKit.Tag]? = nil,
      content: String? = nil, sig: Signature? = nil
    ) -> Event {
      Event(
        id: id ?? event.id, pubkey: pubkey ?? event.pubkey, createdAt: createdAt ?? event.createdAt,
        kind: kind ?? event.kind, tags: tags ?? event.tags, content: content ?? event.content, sig: sig ?? event.sig)
    }

    #expect(rebuilt().verify() == .valid)
    let zeroID = try #require(EventID(hex: String(repeating: "00", count: 32)))
    for tampered in [
      rebuilt(content: "Original"), rebuilt(createdAt: 1_700_000_001), rebuilt(kind: 7), rebuilt(tags: [["t", "y"]]),
      rebuilt(tags: []), rebuilt(content: "original "),
      rebuilt(id: zeroID),
    ] {
      guard case .idMismatch = tampered.verify() else {
        Issue.record("tampering not detected: \(tampered.rawJSONString)")
        continue
      }
    }

    // A signature over another id, or a flipped bit, fails with the right id.
    let other = alice.sign(createdAt: 1, kind: 1, content: "other")
    #expect(rebuilt(sig: other.sig).verify() == .invalidSignature)
    var sigBytes = event.sig.bytes
    sigBytes[63] ^= 1
    let flipped = try #require(Signature(bytes: sigBytes))
    #expect(rebuilt(sig: flipped).verify() == .invalidSignature)

    // Bob's key over Alice's signature: the id is recomputed for Bob, the signature is Alice's.
    let bob = TestSigner(label: "bob").publicKey
    let bobID = EventVerifier.id(
      pubkey: bob, createdAt: event.createdAt, kind: 1, tags: event.tags, content: event.content)
    #expect(rebuilt(id: bobID, pubkey: bob, sig: alice.signature(of: bobID)).verify() == .invalidSignature)

    // A public key that is not on the curve (BIP-340 vector 5's key) cannot verify anything.
    let offCurve = try #require(PublicKey(hex: "eefdea4cdb677750a420fee807eacf21eb9898ae79b9768766e4faa04a2d4a34"))
    let offCurveID = EventVerifier.id(pubkey: offCurve, createdAt: 1, kind: 1, tags: [], content: "")
    let offCurveEvent = Event(
      id: offCurveID, pubkey: offCurve, createdAt: 1, kind: 1, tags: [], content: "", sig: event.sig)
    #expect(offCurveEvent.verify() == .invalidSignature)
  }

  @Test func batchKeepsOrder() {
    let signer = TestSigner(label: "batch")
    let good = (0..<5).map { signer.sign(createdAt: Int64($0), kind: 1, content: "n\($0)") }
    let bad = Event(
      id: good[1].id, pubkey: good[1].pubkey, createdAt: good[1].createdAt, kind: 1, tags: [], content: "n1",
      sig: good[2].sig)
    let results = EventVerifier.verify([good[0], bad, good[2], good[3], good[4]])
    #expect(results == [.valid, .invalidSignature, .valid, .valid, .valid])
  }
}
