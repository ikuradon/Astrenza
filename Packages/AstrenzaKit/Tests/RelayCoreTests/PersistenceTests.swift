import AstrenzaCore
import NostrKit
import Testing

@testable import RelayCore

struct PersistenceTests {
  @Test func learnedTimesAreStoredAsWallClockTimesAndRestoredOnTheNewClock() {
    var learned = LearnedLimits()
    learned.concurrencyCap = 3
    learned.rateLevel = ["REQ": 2]
    let shape = Filter(kinds: [1]).shape
    learned.refusedShapes = [shape: 1]
    learned.classes = [.searchOnly]
    learned.learnedAt = [
      .concurrencyCap: .seconds(10), .shape(shape): .seconds(20), .relayClass(.searchOnly): .seconds(30),
    ]
    let saving = WallClockMapping(instant: .seconds(40), unixMilliseconds: 1_700_000_040_000)
    let persisted = PersistedLearnedLimits(learned, mapping: saving)
    #expect(persisted.learnedAtUnixMilliseconds[.concurrencyCap] == 1_700_000_010_000)
    // Relaunched a day later: the new monotonic clock starts at zero.
    let restoring = WallClockMapping(instant: .zero, unixMilliseconds: 1_700_086_400_000)
    let restored = persisted.restored(mapping: restoring)
    #expect(restored.concurrencyCap == 3)
    #expect(restored.rateLevel == ["REQ": 2])
    #expect(restored.refusedShapes == [shape: 1])
    #expect(restored.classes == [.searchOnly])
    #expect(restored.learnedAt[.concurrencyCap] == Instant(milliseconds: 10_000 - 86_400_000))
    #expect(restored.learnedAt[.relayClass(.searchOnly)] == Instant(milliseconds: 30_000 - 86_400_000))
  }

  @Test func aTimeAfterTheRestoreCountsAsNow() {
    var learned = LearnedLimits()
    learned.concurrencyCap = 2
    learned.learnedAt = [.concurrencyCap: .seconds(100)]
    let persisted = PersistedLearnedLimits(
      learned, mapping: WallClockMapping(instant: .zero, unixMilliseconds: 5_000_000))
    // The wall clock was moved back since the save.
    let restored = persisted.restored(mapping: WallClockMapping(instant: .seconds(7), unixMilliseconds: 1_000_000))
    #expect(restored.learnedAt[.concurrencyCap] == .seconds(7))
  }

  @Test(
    arguments: [
      ("wss://Relay.Example.COM/", "wss://relay.example.com"),
      ("WSS://relay.example.com", "wss://relay.example.com"),
      ("  wss://relay.example.com/nostr/  ", "wss://relay.example.com/nostr"),
      ("ws://relay.example.com:8080", "ws://relay.example.com:8080"),
    ])
  func relayAddressesAreNormalised(_ text: String, _ expected: String) {
    #expect(RelayURL(normalizing: text) == RelayURL(expected))
  }

  @Test(
    arguments: [
      "https://relay.example.com", "relay.example.com", "wss://", "wss://relay.example.com@relay.example.net",
      "wss://relay.example.com/?x=1", "wss://relay.example.com/#a", "wss://relay.example.com/a b",
    ])
  func otherAddressesAreRefused(_ text: String) {
    #expect(RelayURL(normalizing: text) == nil)
  }

  /// A written-out default port names the relay without it, in any spelling of ASCII digits the route rule takes.
  @Test(
    arguments: [
      ("wss://relay.example.com:443", "wss://relay.example.com"),
      ("wss://relay.example.com:0443", "wss://relay.example.com"),
      ("WSS://Relay.Example.com:00443/nostr/", "wss://relay.example.com/nostr"),
      ("ws://relay.example.com:80", "ws://relay.example.com"),
      ("ws://relay.example.com:080/", "ws://relay.example.com"),
    ])
  func defaultPortsAreFolded(_ text: String, _ expected: String) {
    #expect(RelayURL(normalizing: text) == RelayURL(expected))
  }

  /// Another port stays, written without leading zeros; each scheme folds only its own default.
  @Test(
    arguments: [
      ("wss://relay.example.com:80", "wss://relay.example.com:80"),
      ("ws://relay.example.com:443", "ws://relay.example.com:443"),
      ("wss://relay.example.com:8443/nostr", "wss://relay.example.com:8443/nostr"),
      ("wss://relay.example.com:08080", "wss://relay.example.com:8080"),
    ])
  func otherPortsAreKept(_ text: String, _ expected: String) {
    #expect(RelayURL(normalizing: text) == RelayURL(expected))
  }

  /// A port the route rule refuses is not folded into one it takes.
  @Test(arguments: ["wss://relay.example.com:1:443", "wss://relay.example.com:000443", "wss://relay.example.com:"])
  func aPortThatIsNotOneNumberIsLeftAsWritten(_ text: String) {
    #expect(RelayURL(normalizing: text) == RelayURL(text))
  }

  @Test func wsAndWSSOfOneHostAreTwoRelays() {
    #expect(RelayURL(normalizing: "ws://relay.example.com") != RelayURL(normalizing: "wss://relay.example.com"))
    #expect(RelayURL(normalizing: "ws://relay.example.com:80") != RelayURL(normalizing: "wss://relay.example.com:443"))
    #expect(RelayURL(normalizing: "WS://relay.example.com/") == RelayURL("ws://relay.example.com"))
  }

  /// Every control character (C0, DEL, C1), the line and paragraph separators and every bidi control, in the host or
  /// in the path.
  static let refusedScalars: [Unicode.Scalar] =
    (Array(0x00...0x1F) + Array(0x7F...0x9F) + [0x2028, 0x2029] + [
      0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069,
    ]).compactMap { Unicode.Scalar(UInt32($0)) }

  @Test func controlAndBidiCharactersAreRefusedAnywhere() {
    #expect(Self.refusedScalars.count == 65 + 2 + 12)
    for scalar in Self.refusedScalars {
      let character = String(Character(scalar))
      for text in [
        "wss://relay.example.com/a\(character)b",
        "wss://" + "sub\(character).relay.example.com", "wss://relay.example.com\(character)/a",
        "ws\(character)s://relay.example.com", "wss://relay.example.com/nostr/\(character)/",
      ] {
        #expect(RelayURL(normalizing: text) == nil, "U+\(String(scalar.value, radix: 16))")
      }
    }
  }

  /// The same characters percent-encoded in the path: every C0 byte and DEL, the C1 characters and the bidi controls
  /// as UTF-8, in either case of hex digit.
  @Test func percentEncodedControlAndBidiCharactersAreRefused() {
    for scalar in Self.refusedScalars {
      let bytes = Array(String(Character(scalar)).utf8)
      for escape in [
        bytes.map { "%" + String($0, radix: 16, uppercase: true).leftPadded }.joined(),
        bytes.map { "%" + String($0, radix: 16, uppercase: false).leftPadded }.joined(),
      ] {
        #expect(RelayURL(normalizing: "wss://relay.example.com/a\(escape)b") == nil, "\(escape)")
      }
    }
    #expect(RelayURL(normalizing: "wss://relay.example.com/%00") == nil)
    #expect(RelayURL(normalizing: "wss://relay.example.com/%1F") == nil)
    #expect(RelayURL(normalizing: "wss://relay.example.com/%7f") == nil)
    #expect(RelayURL(normalizing: "wss://relay.example.com/%E2%80%AE") == nil)
    #expect(RelayURL(normalizing: "wss://relay.example.com/%E2%80%A8") == nil)
    #expect(RelayURL(normalizing: "wss://relay.example.com/a\u{2029}b") == nil)
  }

  /// An escape whose text the check cannot read refuses the address: a `%` without two hex digits, or bytes that are
  /// not UTF-8.
  @Test(arguments: ["/%", "/%4", "/%G1", "/a%2", "/%FF", "/%C2", "/%C2%41", "/%E2%80"])
  func unreadableEscapesAreRefused(_ path: String) {
    #expect(RelayURL(normalizing: "wss://relay.example.com" + path) == nil)
  }

  /// Other escapes stay as written: relays name paths with them.
  @Test(arguments: ["/%20", "/caf%C3%A9", "/a%2Fb", "/%7E", "/%e2%82%ac", "/%C2%A0"])
  func otherEscapesStay(_ path: String) {
    #expect(RelayURL(normalizing: "wss://relay.example.com" + path) == RelayURL("wss://relay.example.com" + path))
  }

  @Test func otherCharactersInThePathStay() {
    let path = "/caf\u{E9}/\u{200B}\u{FEFF}"
    #expect(RelayURL(normalizing: "wss://relay.example.com" + path) == RelayURL("wss://relay.example.com" + path))
  }

  /// The display form replaces every refused character with U+FFFD and leaves everything else as it is.
  @Test func theDisplayFormReplacesEveryRefusedCharacter() {
    for scalar in Self.refusedScalars {
      let text = "wss://relay.example.com/a\(String(Character(scalar)))b"
      #expect(
        RelayURL.displayForm(of: text) == "wss://relay.example.com/a\u{FFFD}b", "U+\(String(scalar.value, radix: 16))")
    }
    #expect(RelayURL.displayForm(of: "\u{202E}\u{202E}") == "\u{FFFD}\u{FFFD}")
    let kept = "wss://Relay.Example.com:0443/caf\u{E9}/%E2%80%AE/\u{200B}\u{200D}\u{FEFF}e\u{301}"
    #expect(RelayURL.displayForm(of: kept) == kept)
    #expect(RelayURL.displayForm(of: "") == "")
  }

  @Test func aDocumentGivesTheRelayInformation() {
    let document = RelayInformationDocument(maxSubscriptions: 5, maxFilters: 3, maxLimit: 100, maxMessageLength: 1000)
    #expect(
      RelayInformation(document: document)
        == RelayInformation(maxSubscriptions: 5, maxFilters: 3, maxLimit: 100, maxMessageLength: 1000))
  }
}

/// Filter shapes compare tag values by their bytes (decision 0002): "café" precomposed and decomposed are two shapes,
/// and values are sorted and deduplicated by their bytes.
struct FilterShapeBytesTests {
  @Test func tagValuesCompareBytes() {
    let composed = Filter(kinds: [1], tagValues: ["t": ["caf\u{E9}"]]).shape
    let decomposed = Filter(kinds: [1], tagValues: ["t": ["cafe\u{301}"]]).shape
    #expect(composed != decomposed)
    #expect(Set([composed, decomposed]).count == 2)
    #expect(composed < decomposed || decomposed < composed, "the order separates them")
  }

  @Test func tagValuesDeduplicateByBytes() {
    let shape = Filter(kinds: [1], tagValues: ["t": ["cafe\u{301}", "caf\u{E9}", "cafe\u{301}"]]).shape
    #expect(shape.tagValues["t"]?.map { Array($0.utf8) } == [Array("cafe\u{301}".utf8), Array("caf\u{E9}".utf8)])
    let reordered = Filter(kinds: [1], tagValues: ["t": ["caf\u{E9}", "cafe\u{301}"]]).shape
    #expect(shape == reordered && shape.hashValue == reordered.hashValue)
  }
}

extension String {
  /// Two hex digits.
  fileprivate var leftPadded: String { count < 2 ? "0" + self : self }
}
