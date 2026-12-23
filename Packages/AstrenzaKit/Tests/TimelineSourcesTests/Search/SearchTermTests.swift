import HomeTimeline
import NostrKit
import NostrTestSupport
import Testing

@testable import TimelineSources

/// What the text in the search field asks for.
struct SearchTermTests {
  static let alice = TestSigner(label: "search-alice")
  static let note = alice.sign(createdAt: 100, kind: 1, content: "note")
  /// Shaped like a private key; it is none, and no account has it.
  static let secret = "nsec1" + String(repeating: "q", count: 58)

  @Test func aNameOfSomethingOpensIt() throws {
    let key = Self.alice.publicKey
    let npub = try NIP19Entity.npub(key).bech32()
    let nprofile = try NIP19Entity.nprofile(ProfilePointer(pubkey: key, relays: ["wss://relay.example.com"])).bech32()
    let nevent = try NIP19Entity.nevent(
      EventPointer(id: Self.note.id, relays: ["wss://relay.example.com"], author: key)
    ).bech32()
    #expect(SearchTerm(" \(npub)\n") == .person(key))
    #expect(SearchTerm("nostr:" + nprofile) == .person(key))
    #expect(try SearchTerm(NIP19Entity.note(Self.note.id).bech32()) == .post(Self.note.id, NoteHints()))
    // Where to look for it goes along.
    #expect(
      SearchTerm("Nostr:" + nevent)
        == .post(Self.note.id, NoteHints(explicit: ["wss://relay.example.com"], author: key)))
    #expect(SearchTerm("#Nostr") == .hashtag("nostr"))
    #expect(SearchTerm("＃写真") == .hashtag("写真"))
    guard case .address(let address, _) = SearchTerm("Alice@example.com") else {
      Issue.record("not an address")
      return
    }
    #expect(address.description == "alice@example.com")
  }

  @Test(arguments: ["node.js", "@alice", "#nostr is fun", "#1", "npub1 unfinished", "alice bob", "C#"])
  func everythingElseIsWords(_ text: String) {
    #expect(SearchTerm(text) == SearchWords(text).map(SearchTerm.words))
  }

  /// Whole or begun, alone or among other words.
  @Test(arguments: [
    secret, "nostr:\(secret)", secret.uppercased(), "nsec1", "my key is \(secret)", "see (\(secret))",
    "look nsec1qqqq", "ncryptsec1qqqq",
  ])
  func aPrivateKeyIsRefused(_ text: String) {
    #expect(SearchTerm(text) == .privateKey)
  }

  /// 64 hexadecimal digits may be a key as well: no relay hears them.
  @Test func hexadecimalKeysStayOnThisDevice() throws {
    let key = Self.alice.publicKey.hex
    #expect(try SearchTerm.askable(#require(SearchWords("who is \(key)"))) == nil)
    #expect(try SearchTerm.askable(#require(SearchWords("  two\n words "))) == "two words")
  }
}
