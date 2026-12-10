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
