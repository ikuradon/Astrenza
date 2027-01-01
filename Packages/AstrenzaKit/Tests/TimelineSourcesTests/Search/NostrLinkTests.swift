import HomeTimeline
import NostrKit
import NostrTestSupport
import Testing

@testable import TimelineSources

/// What a `nostr:` link that another app opens asks for, and what is refused.
struct NostrLinkTests {
  private static let alice = SearchTermTests.alice.publicKey
  private static let relay = "wss://relay.example.com"

  private func pointer(_ kind: Int, _ identifier: String = "a") -> AddressPointer {
    AddressPointer(
      coordinate: EventCoordinate(kind: kind, pubkey: Self.alice, identifier: identifier), relays: [Self.relay])
  }

  private func link(_ entity: NIP19Entity) throws -> NostrLink { try NostrLink("nostr:" + entity.bech32()) }

  @Test func everyAddressOpensWhatItNames() throws {
    let note = SearchTermTests.note.id
    let hints = NoteHints(explicit: [Self.relay], author: Self.alice)
    #expect(try link(.npub(Self.alice)) == .person(Self.alice))
    #expect(try link(.nprofile(ProfilePointer(pubkey: Self.alice, relays: [Self.relay]))) == .person(Self.alice))
    #expect(try link(.note(note)) == .post(.id(note), NoteHints()))
    #expect(
      try link(.nevent(EventPointer(id: note, relays: [Self.relay], author: Self.alice))) == .post(.id(note), hints))
    #expect(try link(.naddr(pointer(30_023))) == .post(.address(pointer(30_023).coordinate), hints))
    #expect(try link(.naddr(pointer(30_000))) == .people(pointer(30_000)))
    #expect(try link(.naddr(pointer(39_089))) == .people(pointer(39_089)))
    #expect(try link(.naddr(pointer(30_030))) == .emoji(pointer(30_030)))
    #expect(NostrLink("nostr:t:Nostr") == .hashtag("nostr") && NostrLink("nostr:%23Nostr") == .hashtag("nostr"))
    // A camera's code is often in capitals.
    #expect(try NostrLink("NOSTR:" + NIP19Entity.npub(Self.alice).bech32().uppercased()) == .person(Self.alice))
  }

  /// A live stream, an old app's list of muted people, and lists that are about the account itself.
  @Test func whatNoScreenShowsIsSaid() throws {
    for other in [pointer(30_311), pointer(30_000, "mute"), pointer(10_002, ""), pointer(30_078)] {
      #expect(try link(.naddr(other)) == .unknown)
    }
  }

  /// Whole or a piece of one, written out or hidden in the address, and never as anything that would carry it on.
  @Test(arguments: [
    SearchTermTests.secret, SearchTermTests.secret.uppercased(), "nsec1", "nsec1qqqq", "ncryptsec1qqqq",
    "%6Esec1\(SearchTermTests.secret.dropFirst(5))", "t:\(SearchTermTests.secret)", "npub1?key=nsec1qqqq",
    "//\(SearchTermTests.secret)",
  ])
  func aPrivateKeyIsRefused(_ address: String) {
    #expect(NostrLink("nostr:" + address) == .privateKey)
  }

  @Test func whatNamesNothingIsRefused() throws {
    let npub = try NIP19Entity.npub(Self.alice).bech32()
    let hex = Self.alice.hex
    let links = [
      "nostr:", "nostr:\(npub.dropLast())", "nostr:\(npub) \(npub)", "nostr:\(npub)?relay=wss://relay.example.com",
      "nostr://\(npub)", "nostr:\(hex)", "nostr:#\(hex)", "nostr:hello", "nostr:t:", "nostr:t:two words",
      "nostr:https://example.com", "nostr:alice@example.com", "https://example.com/\(npub)",
      "javascript:alert(1)", "", "nostr:t:" + String(repeating: "a", count: 10_000),
    ]
    for link in links { #expect(NostrLink(link) == .unreadable, "\(link.prefix(80))") }
  }
}
