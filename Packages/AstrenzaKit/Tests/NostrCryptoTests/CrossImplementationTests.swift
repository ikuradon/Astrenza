import Foundation
import NostrKit
import NostrTestSupport
import Testing

@testable import NostrCrypto

/// Events serialized, hashed and signed by an independent implementation (nostr-tools, see
/// `Tests/Fixtures/Nostr/README.md`), with throwaway keys and synthetic content only.
struct CrossImplementationFixture: Decodable, Sendable, CustomTestStringConvertible {
  let name: String
  let label: String
  let event: String
  let serialization: String
  let divergesFromNIP01: Bool

  var testDescription: String { name }

  private struct File: Decodable {
    let cases: [CrossImplementationFixture]
  }

  static let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Fixtures/Nostr/nip01-cross-check.json")

  static let all: [CrossImplementationFixture] = {
    guard let data = try? Data(contentsOf: url), let file = try? JSONDecoder().decode(File.self, from: data) else {
      return []
    }
    return file.cases
  }()
}

struct CrossImplementationTests {
  @Test func fixturesLoad() {
    #expect(CrossImplementationFixture.all.count == 16)
    #expect(CrossImplementationFixture.all.filter(\.divergesFromNIP01).count == 2)
  }

  @Test(arguments: CrossImplementationFixture.all.filter { !$0.divergesFromNIP01 })
  func matchesNostrTools(_ fixture: CrossImplementationFixture) throws {
    let event = try Event(json: fixture.event)
    #expect(event.rawJSONString == fixture.event)
    // Same throwaway key derivation in both implementations.
    #expect(event.pubkey == TestSigner(label: fixture.label).publicKey)
    #expect(event.canonicalSerialization == Array(fixture.serialization.utf8))
    #expect(EventVerifier.computedID(of: event) == event.id)
    #expect(event.verify() == .valid)
    // Our signer gives the same id for the same fields (signatures differ: nostr-tools uses random aux data).
    let ours = TestSigner(label: fixture.label).sign(
      createdAt: event.createdAt, kind: event.kind, tags: event.tags, content: event.content)
    #expect(ours.id == event.id)
    #expect(ours.verify() == .valid)
  }

  /// nostr-tools serializes with `JSON.stringify`, which writes control characters other than the seven NIP-01
  /// escapes as `\u00XX`; NIP-01 says to write them verbatim. The strict id differs, and verification accepts the
  /// `JSON.stringify` id as a second candidate (decision 0003, "Event ids").
  @Test(arguments: CrossImplementationFixture.all.filter(\.divergesFromNIP01))
  func controlCharactersVerifyInTheJSONStringifyForm(_ fixture: CrossImplementationFixture) throws {
    let event = try Event(json: fixture.event)
    #expect(fixture.serialization.contains("\\u00"))
    #expect(event.pubkey == TestSigner(label: fixture.label).publicKey)
    #expect(event.containsUnlistedControlCharacters)
    #expect(event.canonicalSerialization != Array(fixture.serialization.utf8))
    #expect(event.jsonStringifySerialization == Array(fixture.serialization.utf8))
    // The strict id stays strict; the event verifies through the second candidate.
    #expect(EventVerifier.computedID(of: event) != event.id)
    #expect(EventVerifier.jsonStringifyID(of: event) == event.id)
    #expect(event.verify() == .valid)
  }

  /// Without unlisted control characters the two forms are the same bytes, so no fixture takes the second path.
  @Test(arguments: CrossImplementationFixture.all.filter { !$0.divergesFromNIP01 })
  func otherFixturesHaveNoSecondCandidate(_ fixture: CrossImplementationFixture) throws {
    let event = try Event(json: fixture.event)
    #expect(!event.containsUnlistedControlCharacters)
    #expect(event.jsonStringifySerialization == event.canonicalSerialization)
    #expect(EventVerifier.jsonStringifyID(of: event) == nil)
  }
}
