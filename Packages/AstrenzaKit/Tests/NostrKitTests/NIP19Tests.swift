import Testing

@testable import NostrKit

/// Examples from NIP-19 and NIP-21 (nostr-protocol/nips at 7b2b4633a305db26e8356bb5454a6c190ad6083e, 2026-12-02).
/// These are public spec vectors, not user data.
struct NIP19Tests {
  static let fiatjafHex = "3bf0c63fcb93463407af97a5e5ee64fa883d107ef9e558472c4eb9aaaefa459d"

  @Test(arguments: [
    ("npub180cvv07tjdrrgpa0j7j7tmnyl2yr6yr7l8j4s3evf6u64th6gkwsyjh6w6", fiatjafHex),
    (
      "npub10elfcs4fr0l0r8af98jlmgdh9c8tcxjvz9qkw038js35mp4dma8qzvjptg",
      "7e7e9c42a91bfef19fa929e5fda1b72e0ebc1a4c1141673e2794234d86addf4e"
    ),
  ])
  func npub(_ bech32: String, _ hex: String) throws {
    let key = try #require(PublicKey(hex: hex))
    #expect(try NIP19Entity(bech32: bech32) == .npub(key))
    #expect(try NIP19Entity.npub(key).bech32() == bech32)
    #expect(try NIP19Entity(bech32: bech32.uppercased()) == .npub(key))
  }

  @Test func nprofileSpecExample() throws {
    let bech32 =
      "nprofile1qqsrhuxx8l9ex335q7he0f09aej04zpazpl0ne2cgukyawd24mayt8gpp4mhxue69uhhytnc9e3k7mgpz4mhxue69uhkg6nzv9ejuumpv34kytnrdaksjlyr9p"
    let expected = ProfilePointer(
      pubkey: try #require(PublicKey(hex: Self.fiatjafHex)), relays: ["wss://r.x.com", "wss://djbas.sadkb.com"])
    #expect(try NIP19Entity(bech32: bech32) == .nprofile(expected))
    #expect(try NIP19Entity.nprofile(expected).bech32() == bech32)
  }

  /// The NIP-21 examples decode, and re-encoding gives the same entity (TLV order may differ from the original).
  @Test(arguments: [
    "npub1sn0wdenkukak0d9dfczzeacvhkrgz92ak56egt7vdgzn8pv2wfqqhrjdv9",
    "nprofile1qqsrhuxx8l9ex335q7he0f09aej04zpazpl0ne2cgukyawd24mayt8gpp4mhxue69uhhytnc9e3k7mgpz4mhxue69uhkg6nzv9ejuumpv34kytnrdaksjlyr9p",
    "nevent1qqstna2yrezu5wghjvswqqculvvwxsrcvu7uc0f78gan4xqhvz49d9spr3mhxue69uhkummnw3ez6un9d3shjtn4de6x2argwghx6egpr4mhxue69uhkummnw3ez6ur4vgh8wetvd3hhyer9wghxuet5nxnepm",
    "naddr1qqyrzwrxvc6ngvfkqyghwumn8ghj7enfv96x5ctx9e3k7mgzyqalp33lewf5vdq847t6te0wvnags0gs0mu72kz8938tn24wlfze6qcyqqq823cph95ag",
    "nprofile1qyxhwumn8ghj7mn0wvhxcmmvqyd8wumn8ghj7un9d3shjtnhv4ehgetjde38gcewvdhk6qpq80cvv07tjdrrgpa0j7j7tmnyl2yr6yr7l8j4s3evf6u64th6gkwswpnfsn",
  ])
  func nip21Examples(_ bech32: String) throws {
    let entity = try NostrURI.entity(from: "nostr:" + bech32)
    #expect(try NIP19Entity(bech32: entity.bech32()) == entity)
    #expect(try NostrURI.entity(from: "NOSTR:" + bech32) == entity)
  }

  @Test func nip21ExampleFields() throws {
    let naddr = try NIP19Entity(
      bech32:
        "naddr1qqyrzwrxvc6ngvfkqyghwumn8ghj7enfv96x5ctx9e3k7mgzyqalp33lewf5vdq847t6te0wvnags0gs0mu72kz8938tn24wlfze6qcyqqq823cph95ag"
    )
    guard case .naddr(let pointer) = naddr else {
      Issue.record("not naddr")
      return
    }
    #expect(pointer.coordinate.kind == 30_023)
    #expect(pointer.coordinate.pubkey.hex == Self.fiatjafHex)
    #expect(!pointer.relays.isEmpty)
    let nprofile = try NIP19Entity(
      bech32:
        "nprofile1qyxhwumn8ghj7mn0wvhxcmmvqyd8wumn8ghj7un9d3shjtnhv4ehgetjde38gcewvdhk6qpq80cvv07tjdrrgpa0j7j7tmnyl2yr6yr7l8j4s3evf6u64th6gkwswpnfsn"
    )
    guard case .nprofile(let profile) = nprofile else {
      Issue.record("not nprofile")
      return
    }
    #expect(profile.pubkey.hex == Self.fiatjafHex)
    #expect(profile.relays.count == 2)
  }

  @Test func synthesizedEntitiesRoundTrip() throws {
    let entities: [NIP19Entity] = [
      .note(Synthetic.idA),
      .nevent(EventPointer(id: Synthetic.idB)),
      .nevent(EventPointer(id: Synthetic.idB, relays: ["wss://relay.example.com"], author: Synthetic.pubkeyA, kind: 1)),
      .naddr(AddressPointer(coordinate: EventCoordinate(kind: 30_023, pubkey: Synthetic.pubkeyB, identifier: ""))),
      .naddr(
        AddressPointer(
          coordinate: EventCoordinate(kind: 30_030, pubkey: Synthetic.pubkeyB, identifier: "set:with:colons 日本"),
          relays: ["wss://a.example.com", "wss://b.example.com"])),
      .nprofile(ProfilePointer(pubkey: Synthetic.pubkeyA)),
    ]
    for entity in entities {
      let bech32 = try entity.bech32()
      #expect(try NIP19Entity(bech32: bech32) == entity, "\(bech32)")
      #expect(try NostrURI.entity(from: NostrURI.uri(for: entity)) == entity)
    }
  }

  @Test func nsecIsRefused() {
    // The NIP-19 spec example. Decoding it must fail: private keys are not handled in M2b.
    #expect(throws: NostrDecodingError.invalidBech32("nsec is not supported")) {
      try NIP19Entity(bech32: "nsec1vl029mgpspedva04g90vltkh6fvh240zqtv9k0t9af8935ke9laqsnlfe5")
    }
    #expect(throws: NostrDecodingError.self) {
      try NostrURI.entity(from: "nostr:nsec1vl029mgpspedva04g90vltkh6fvh240zqtv9k0t9af8935ke9laqsnlfe5")
    }
  }

  @Test(arguments: [
    "",
    "npub",
    "npub1",
    // Checksum broken (last character changed).
    "npub180cvv07tjdrrgpa0j7j7tmnyl2yr6yr7l8j4s3evf6u64th6gkwsyjh6w7",
    // Mixed case.
    "npub180cvv07tjdrrgpa0j7j7tmnyl2yr6yr7l8j4s3evf6u64th6gkwsyjh6W6",
    // Character outside the bech32 alphabet ("b").
    "npub1b0cvv07tjdrrgpa0j7j7tmnyl2yr6yr7l8j4s3evf6u64th6gkwsyjh6w6",
    // Unknown or deprecated prefixes (two BIP-173 vectors and an nrelay-looking string).
    "a12uel5l",
    "abcdef1qpzry9x8gf2tvdw0s3jn54khce6mua7lmqqqxw",
    "nrelay1qq28wumn8ghj7un9d3shjtnyv9kh2uewd9hsc5zt2x",
    // A bech32m checksum (BIP-350 vector), not bech32.
    "a1lqfn3a",
    // Not a nostr URI.
    "nostr:",
    "web+nostr:npub10elfcs4fr0l0r8af98jlmgdh9c8tcxjvz9qkw038js35mp4dma8qzvjptg",
  ])
  func rejectsInvalidStrings(_ string: String) {
    #expect(throws: NostrDecodingError.self) { try NIP19Entity(bech32: string) }
    #expect(throws: NostrDecodingError.self) { try NostrURI.entity(from: string) }
  }

  @Test func rejectsWrongLengthsAndMissingTLV() {
    let shortKey = Bech32.encode(hrp: "npub", data: Array(repeating: 1, count: 31))
    #expect(throws: NostrDecodingError.self) { try NIP19Entity(bech32: shortKey) }
    let noSpecial = Bech32.encode(hrp: "nevent", data: [1, 3] + Array("wss".utf8))
    #expect(throws: NostrDecodingError.self) { try NIP19Entity(bech32: noSpecial) }
    let truncated = Bech32.encode(hrp: "nevent", data: [0, 32] + Array(repeating: 1, count: 31))
    #expect(throws: NostrDecodingError.self) { try NIP19Entity(bech32: truncated) }
    let badKind = Bech32.encode(hrp: "nevent", data: [0, 32] + Array(repeating: 1, count: 32) + [3, 2, 0, 1])
    #expect(throws: NostrDecodingError.self) { try NIP19Entity(bech32: badKind) }
    let naddrWithoutKind = Bech32.encode(hrp: "naddr", data: [0, 0, 2, 32] + Array(repeating: 1, count: 32))
    #expect(throws: NostrDecodingError.self) { try NIP19Entity(bech32: naddrWithoutKind) }
    let tooLong = "npub1" + String(repeating: "q", count: Bech32.maxLength)
    #expect(throws: NostrDecodingError.self) { try NIP19Entity(bech32: tooLong) }
  }

  @Test func ignoresUnknownTLVTypes() throws {
    let data: [UInt8] = [9, 2, 0xAA, 0xBB, 0, 32] + Synthetic.idA.bytes + [1, 3] + Array("wss".utf8)
    #expect(
      try NIP19Entity(bech32: Bech32.encode(hrp: "nevent", data: data))
        == .nevent(EventPointer(id: Synthetic.idA, relays: ["wss"])))
  }

  @Test func refusesUnencodableEntities() {
    let longRelay = "wss://" + String(repeating: "r", count: 250) + ".example.com"
    #expect(throws: NostrEncodingError.self) {
      try NIP19Entity.nprofile(ProfilePointer(pubkey: Synthetic.pubkeyA, relays: [longRelay])).bech32()
    }
    #expect(throws: NostrEncodingError.self) {
      try NIP19Entity.nevent(EventPointer(id: Synthetic.idA, kind: -1)).bech32()
    }
  }

  @Test func seededRandomStringsNeverTrap() {
    var generator = SplitMix64(seed: 19)
    let alphabet = Array("qpzry9x8gf2tvdw0s3jn54khce6mua7l1nostr:QPZ".utf8)
    for _ in 0..<3000 {
      let length = Int.random(in: 0...120, using: &generator)
      let bytes = (0..<length).map { _ in alphabet[Int.random(in: 0..<alphabet.count, using: &generator)] }
      let string = String(validating: bytes, as: UTF8.self) ?? ""
      _ = try? NIP19Entity(bech32: "nevent1" + string)
      _ = try? NIP19Entity(bech32: string)
      _ = NostrURI.references(in: string)
    }
  }

  @Test func findsURIsInText() throws {
    let npub = "npub10elfcs4fr0l0r8af98jlmgdh9c8tcxjvz9qkw038js35mp4dma8qzvjptg"
    let note = try NIP19Entity.note(Synthetic.idA).bech32()
    let text = "hi nostr:\(npub), see Nostr:\(note).\nnostr:npub1invalid nostr: nostr:nsec1x 日本nostr:\(npub)"
    let references = NostrURI.references(in: text)
    #expect(references.map(\.entity).count == 3)
    #expect(String(text[references[0].range]) == "nostr:\(npub)")
    #expect(String(text[references[1].range]) == "Nostr:\(note)")
    #expect(references[1].entity == .note(Synthetic.idA))
    #expect(String(text[references[2].range]) == "nostr:\(npub)")
  }

  /// A kind outside `Event.kindRange` cannot name an addressable event, so such an `naddr` is refused.
  @Test func naddrKindOutOfRange() throws {
    func naddr(kind: UInt32) -> String {
      let kindBytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: kind >> $0) }
      let data: [UInt8] = [0, 1, UInt8(ascii: "d"), 2, 32] + Synthetic.pubkeyA.bytes + [3, 4] + kindBytes
      return Bech32.encode(hrp: "naddr", data: data)
    }
    let valid = try NIP19Entity(bech32: naddr(kind: 65_535))
    #expect(
      valid
        == .naddr(AddressPointer(coordinate: EventCoordinate(kind: 65_535, pubkey: Synthetic.pubkeyA, identifier: "d")))
    )
    for kind: UInt32 in [65_536, 4_294_967_295] {
      #expect(throws: NostrDecodingError.self) { try NIP19Entity(bech32: naddr(kind: kind)) }
    }
  }

  /// A doubled scheme, a common paste mistake, yields the inner URI; decoding a single URI stays strict.
  @Test func doubledSchemeInText() throws {
    let note = try NIP19Entity.note(Synthetic.idA).bech32()
    let text = "see nostr:nostr:\(note) and NOSTR:nostr:\(note)"
    let references = NostrURI.references(in: text)
    #expect(references.map { String(text[$0.range]) } == ["nostr:\(note)", "nostr:\(note)"])
    #expect(references.map(\.entity) == [.note(Synthetic.idA), .note(Synthetic.idA)])
    #expect(throws: NostrDecodingError.self) { try NostrURI.entity(from: "nostr:nostr:\(note)") }
  }

  @Test func coordinates() throws {
    let hex = Synthetic.pubkeyA.hex
    #expect(
      EventCoordinate("30023:\(hex):abcd")
        == EventCoordinate(kind: 30_023, pubkey: Synthetic.pubkeyA, identifier: "abcd"))
    #expect(EventCoordinate("10002:\(hex):")?.identifier == "")
    #expect(EventCoordinate("30023:\(hex):a:b")?.identifier == "a:b")
    #expect(EventCoordinate("30023:\(hex):a:b")?.description == "30023:\(hex):a:b")
    // A d tag starting with a combining mark: the colon before it is still a separator, and the string round-trips.
    for identifier in ["\u{301}d", "\u{3099}", ":\u{301}"] {
      let coordinate = EventCoordinate(kind: 30_023, pubkey: Synthetic.pubkeyA, identifier: identifier)
      #expect(EventCoordinate(coordinate.description) == coordinate, "\(identifier.unicodeScalars.map(\.value))")
    }
    for invalid in ["30023:\(hex)", "x:\(hex):d", "-1:\(hex):d", "+1:\(hex):d", "70000:\(hex):d", "1:abc:d", ""] {
      #expect(EventCoordinate(invalid) == nil, "\(invalid)")
    }
  }

  /// The d identifier compares by its bytes (decision 0002): "café" precomposed and decomposed are canonically
  /// equivalent Swift strings but two coordinates, as relays and the store's addressable key see them.
  @Test func coordinatesCompareBytes() throws {
    let composed = EventCoordinate(kind: 30_023, pubkey: Synthetic.pubkeyA, identifier: "caf\u{E9}")
    let decomposed = EventCoordinate(kind: 30_023, pubkey: Synthetic.pubkeyA, identifier: "cafe\u{301}")
    #expect(composed.identifier == decomposed.identifier, "the strings are canonically equivalent")
    #expect(composed != decomposed)
    #expect(Set([composed, decomposed]).count == 2)
    #expect(composed == EventCoordinate(composed.description))
    #expect(decomposed == EventCoordinate(decomposed.description))
  }
}
