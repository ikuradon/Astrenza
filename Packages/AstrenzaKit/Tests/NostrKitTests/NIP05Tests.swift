import Testing

@testable import NostrKit

/// NIP-05 addresses and documents and kind 0 metadata, on synthetic values (R12; names and hosts are examples).
struct NIP05Tests {
  @Test func addressesAreLowerCasedAndABareDomainMeansUnderscore() throws {
    let address = try #require(NIP05Address("Alice_1.x-y@Example.COM"))
    #expect(address.name == "alice_1.x-y" && address.domain == "example.com")
    #expect(address.documentPath == "/.well-known/nostr.json?name=alice_1.x-y")
    let bare = try #require(NIP05Address("example.com"))
    #expect(bare.name == "_" && bare.description == "_@example.com" && bare.shown == "example.com")
  }

  @Test(arguments: [
    "", "@example.com", "alice@", "alice@@example.com", "a@b@example.com", "al ice@example.com", "alice+x@example.com",
    "alice@localhost", "alice@127.0.0.1", "alice@example.com:8443", "alice@example.com/path", "alice@[::1]",
    "alice@-example.com", "alice@example..com", "álice@example.com", "alice@exämple.com", "alice@example.com?x=1",
  ])
  func malformedAddressesAreRefused(_ text: String) {
    #expect(NIP05Address(text) == nil)
  }

  @Test func aDocumentResolvesTheNameAndItsRelays() throws {
    let key = Synthetic.pubkeyA.hex
    let json = """
      {"names":{"alice":"\(key)","bob":"\(key.uppercased())","carol":7},\
      "relays":{"\(key)":["wss://relay.example.com","wss://other.example.com"],"\(Synthetic.pubkeyB.hex)":"wss://x.example.com"}}
      """
    let document = try NIP05Document(json: Array(json.utf8))
    let alice = try #require(NIP05Address("Alice@example.com"))
    let resolved = try #require(document.resolve(alice))
    #expect(resolved.publicKey == Synthetic.pubkeyA)
    #expect(resolved.relays == ["wss://relay.example.com", "wss://other.example.com"])
    #expect(NIP05Address("bob@example.com").flatMap(document.resolve) == nil, "keys must be lowercase hex")
    #expect(NIP05Address("carol@example.com").flatMap(document.resolve) == nil)
    #expect(document.relays[Synthetic.pubkeyB] == nil, "relays that are not an array of strings are left out")
  }

  /// Names are the same in capitals: a document may write them so, and an address too.
  @Test func aNameTheDocumentWritesWithCapitalsResolves() throws {
    let (haru, mio) = (Synthetic.pubkeyA, Synthetic.pubkeyB)
    let json = #"{"names":{"Haru":"\#(haru.hex)","mio":"\#(mio.hex)","MIO":"\#(haru.hex)"}}"#
    let document = try NIP05Document(json: Array(json.utf8))
    #expect(NIP05Address("Haru@example.com").flatMap(document.resolve)?.publicKey == haru)
    #expect(NIP05Address("Mio@example.com").flatMap(document.resolve)?.publicKey == mio, "the plain one counts")
  }

  @Test func aNameWithoutRelaysResolvesWithNone() throws {
    let document = try NIP05Document(json: Array(#"{"names":{"_":"\#(Synthetic.pubkeyB.hex)"}}"#.utf8))
    let resolved = try #require(NIP05Address("example.com").flatMap(document.resolve))
    #expect(resolved.publicKey == Synthetic.pubkeyB && resolved.relays.isEmpty)
  }

  @Test(arguments: [
    #"{"names":{"alice":"a"},"names":{}}"#, #"["names"]"#, #"{"names":"alice"}"#, #"{"names":{}} trailing"#,
    #"{"names":{"alice":"\ud800"}}"#,
  ])
  func malformedDocumentsFail(_ json: String) {
    #expect(throws: NostrDecodingError.self) { try NIP05Document(json: Array(json.utf8)) }
  }

  @Test func profileMetadataIsReadLeniently() throws {
    let content = #"{"name":"alice","display_name":"Alice","picture":"https://example.com/a.png","nip05":7,"about":1}"#
    let metadata = try #require(ProfileMetadata(event: Synthetic.event(kind: 0, content: content)))
    #expect(metadata.name == "alice" && metadata.displayName == "Alice" && metadata.shownName == "Alice")
    #expect(metadata.picture == "https://example.com/a.png")
    #expect(metadata.nip05 == nil, "a field of the wrong type reads as absent")
    #expect(metadata.about == nil, "a field of the wrong type reads as absent")
    let bio = try #require(
      ProfileMetadata(event: Synthetic.event(kind: 0, content: #"{"about":"line one\nline two"}"#)))
    #expect(bio.about == "line one\nline two")
    #expect(ProfileMetadata(event: Synthetic.event(kind: 0, content: "not json")) == nil)
    #expect(ProfileMetadata(event: Synthetic.event(kind: 1, content: content)) == nil)
    let empty = try #require(
      ProfileMetadata(event: Synthetic.event(kind: 0, content: #"{"name":"","display_name":""}"#)))
    #expect(empty.shownName == nil)
  }
}
