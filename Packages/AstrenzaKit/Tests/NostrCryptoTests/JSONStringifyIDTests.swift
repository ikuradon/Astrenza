import Crypto
import NostrKit
import NostrTestSupport
import Testing

@testable import NostrCrypto

/// The second id candidate for events with control characters (decision 0003, "Event ids"): only the exact
/// `JSON.stringify` form is accepted, never a mix, never another escape style, never for events without such
/// characters.
struct JSONStringifyIDTests {
  static let alice = TestSigner(label: "alice")

  /// An event with `alice`'s key whose id is SHA-256 of `preimage` and whose signature over that id is valid, so only
  /// the id check can reject it.
  static func event(tags: [NostrKit.Tag] = [], content: String, preimage: String) throws -> Event {
    let id = try #require(EventID(bytes: Array(Crypto.SHA256.hash(data: Array(preimage.utf8)))))
    return Event(
      id: id, pubkey: alice.publicKey, createdAt: 1_700_000_000, kind: 1, tags: tags, content: content,
      sig: alice.signature(of: id))
  }

  static func preimage(tags: String = "", content: String) -> String {
    "[0,\"\(alice.publicKey.hex)\",1700000000,1,[\(tags)],\"\(content)\"]"
  }

  @Test func bothExactFormsVerify() throws {
    let content = "a\u{01}b\u{1F}c\n"
    let strict = try Self.event(content: content, preimage: Self.preimage(content: "a\u{01}b\u{1F}c\\n"))
    #expect(strict.verify() == .valid)
    let stringify = try Self.event(content: content, preimage: Self.preimage(content: "a\\u0001b\\u001fc\\n"))
    #expect(stringify.jsonStringifySerialization == Array(Self.preimage(content: "a\\u0001b\\u001fc\\n").utf8))
    #expect(stringify.verify() == .valid)
    // In tags too.
    let tagged = try Self.event(
      tags: [["t", "\u{1B}"]], content: "x", preimage: Self.preimage(tags: "[\"t\",\"\\u001b\"]", content: "x"))
    #expect(tagged.verify() == .valid)
  }

  @Test func idMatchingNeitherFormFails() throws {
    let content = "a\u{01}b"
    for preimage in [
      // Upper-case hex digits: JSON.stringify writes lower case.
      Self.preimage(content: "a\\u0001b".replacingOccurrences(of: "u0001", with: "U0001")),
      Self.preimage(content: "a\\u0001b").replacingOccurrences(of: "\\u0001", with: "\\u0001 "),
      Self.preimage(content: "a\\x01b"),
      Self.preimage(content: "a\\u0001B"),
    ] {
      let event = try Self.event(content: content, preimage: preimage)
      #expect(event.verify() == .idMismatch(computed: EventVerifier.computedID(of: event)), "\(preimage)")
    }
  }

  /// One control character escaped and another raw, or the other way round, matches neither form.
  @Test func forgedMixesFail() throws {
    let content = "\u{01}\u{02}"
    for mixed in ["\\u0001\u{02}", "\u{01}\\u0002"] {
      let event = try Self.event(content: content, preimage: Self.preimage(content: mixed))
      #expect(!event.verify().isValid, "\(mixed)")
    }
    // Content and tags must use the same form.
    let tags: [NostrKit.Tag] = [["t", "\u{01}"]]
    for (tag, body) in [("\\u0001", "\u{01}"), ("\u{01}", "\\u0001")] {
      let event = try Self.event(
        tags: tags, content: "\u{01}", preimage: Self.preimage(tags: "[\"t\",\"\(tag)\"]", content: body))
      #expect(!event.verify().isValid, "\(tag) \(body)")
    }
  }

  /// Without unlisted control characters there is no second candidate: a `\u00XX` spelling of a listed escape, of
  /// DEL, or of a printable character is not accepted.
  @Test func eventsWithoutSuchCharactersNeverTakeTheSecondPath() throws {
    for (content, preimage) in [
      ("a\nb\t", "a\\u000ab\\u0009"), ("\u{7F}", "\\u007f"), ("A", "\\u0041"),
      ("\u{08}\u{0C}\r", "\\u0008\\u000c\\u000d"),
    ] {
      let event = try Self.event(content: content, preimage: Self.preimage(content: preimage))
      #expect(!event.containsUnlistedControlCharacters)
      #expect(EventVerifier.jsonStringifyID(of: event) == nil)
      #expect(event.verify() == .idMismatch(computed: EventVerifier.computedID(of: event)), "\(preimage)")
    }
    // A listed escape spelled \u00XX next to an unlisted character is not the JSON.stringify form either.
    let event = try Self.event(content: "\u{01}\n", preimage: Self.preimage(content: "\\u0001\\u000a"))
    #expect(!event.verify().isValid)
  }

  /// The signature still decides: the right stringify id with a signature over something else fails.
  @Test func stringifyIDWithABadSignatureFails() throws {
    let valid = try Self.event(content: "\u{01}", preimage: Self.preimage(content: "\\u0001"))
    let other = Self.alice.sign(createdAt: 1, kind: 1, content: "other")
    let forged = Event(
      id: valid.id, pubkey: valid.pubkey, createdAt: valid.createdAt, kind: valid.kind, tags: valid.tags,
      content: valid.content, sig: other.sig)
    #expect(forged.verify() == .invalidSignature)
  }
}
