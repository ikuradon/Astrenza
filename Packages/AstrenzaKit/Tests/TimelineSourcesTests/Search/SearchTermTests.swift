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
    #expect(try SearchTerm(NIP19Entity.note(Self.note.id).bech32()) == .post(Self.note.postName, NoteHints()))
    // Where to look for it goes along.
    #expect(
      SearchTerm("Nostr:" + nevent)
        == .post(Self.note.postName, NoteHints(explicit: ["wss://relay.example.com"], author: key)))
    #expect(SearchTerm("#Nostr") == .hashtag("nostr"))
    #expect(SearchTerm("＃写真") == .hashtag("写真"))
    guard case .address(let address, _) = SearchTerm("Alice@example.com") else {
      Issue.record("not an address")
      return
    }
    #expect(address.description == "alice@example.com")
  }

  /// An article opens by its address. What any other address names no screen shows: nobody looks for it as a word.
  @Test func anAddressOpensItsArticleAndIsNeverAskedForAsWords() throws {
    func pasted(_ kind: Int) throws -> (pointer: AddressPointer, code: String) {
      let coordinate = EventCoordinate(kind: kind, pubkey: Self.alice.publicKey, identifier: "a")
      let pointer = AddressPointer(coordinate: coordinate, relays: ["wss://relay.example.com"])
      return (pointer, try NIP19Entity.naddr(pointer).bech32())
    }
    let article = try pasted(30_023)
    let hints = NoteHints(explicit: ["wss://relay.example.com"], author: Self.alice.publicKey)
    for text in [article.code, "nostr:\(article.code)", article.code.uppercased()] {
      #expect(SearchTerm(text) == .post(.address(article.pointer.coordinate), hints))
    }
    let list = try pasted(30_000).code
    for text in [article.code, list, "nostr:\(list)", list.uppercased(), String(list.dropLast())] {
      #expect(SearchTerm.askable(text) == nil, "\(text)")
    }
  }

  @Test(arguments: ["node.js", "@alice", "#nostr is fun", "#1", "npub1 unfinished", "alice bob", "C#"])
  func everythingElseIsWords(_ text: String) {
    #expect(SearchTerm(text) == SearchWords(text).map(SearchTerm.words))
  }

  /// Whole or a piece of one, alone, among other words or right after a letter.
  @Test(arguments: [
    secret, "nostr:\(secret)", secret.uppercased(), "nsec1", "my key is \(secret)", "see (\(secret))",
    "look nsec1qqqq", "ncryptsec1qqqq", "\"nsec1qqqq", "key:nsec1qqqq", "(nsec1qqqq", "\"ncryptsec1qqqq",
    "key:ncryptsec1qqqq", "秘密鍵\(secret.prefix(40))", "秘密鍵ncryptsec1\(secret.suffix(30))",
  ])
  func aPrivateKeyIsRefused(_ text: String) {
    #expect(SearchTerm(text) == .privateKey && SearchTerm.refusesToKeep(text))
  }

  /// 64 hexadecimal digits may be a key as well: no relay hears them, neither as words nor as a hashtag, and no domain
  /// as the name before it, however much is typed before them.
  @Test(arguments: ["who is KEY", "#KEY", "KEY@example.com", String(repeating: "word ", count: 60) + "KEY"])
  func hexadecimalKeysStayOnThisDevice(_ text: String) {
    let text = text.replacing("KEY", with: Self.alice.publicKey.hex)
    #expect(SearchTerm(text) == SearchWords(text).map(SearchTerm.words))
    #expect(SearchTerm.askable(text) == nil)
    #expect(SearchTerm.refusesToKeep(text), "nor is it stored as the words of a timeline")
  }

  @Test func onlyWordsAreAskable() {
    #expect(SearchTerm.askable("  two\n words ") == "two words")
    #expect(SearchTerm.askable("#nostr") == nil && SearchTerm.askable("") == nil)
  }
}
