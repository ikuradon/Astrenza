import Compose
import NostrCrypto
import NostrKit
import NostrTestSupport
import Testing

private let me = TestSigner(label: "records-me")
private let now: Int64 = 1_700_000_100
private let key = "nsec1" + String(repeating: "q", count: 58)

struct ProfileDraftTests {
  static func profile(_ content: String, at time: Int64 = now - 10, tags: [NostrKit.Tag] = []) -> Event {
    me.sign(createdAt: time, kind: 0, tags: tags, content: content)
  }

  static func edited(_ shown: ProfileFields, _ changes: [ProfileFields.Field: String]) -> ProfileFields {
    var fields = shown
    for (field, text) in changes { fields[field] = text }
    return fields
  }

  /// A profile is replaced as a whole: what other apps wrote into it stays, down to the digits of a number.
  @Test func aChangeKeepsEverythingElseInTheProfile() throws {
    let content =
      #"{ "bot":false, "name":"old", "birthday":{"year":1990,"x":[1.50,null]}, "website":"http://old.example.com","#
      + #" "lud06":"kept", "n":12345678901234567890, "about":"a \"line\"\nand 日本語" }"#
    let newest = Self.profile(
      content, at: now + 500, tags: [["emoji", "x", "https://example.com/x.png"], ["i", "id"]])
    let shown = ProfileFields(newest)
    #expect(shown[.name] == "old" && shown[.about] == "a \"line\"\nand 日本語" && shown[.picture].isEmpty)
    let fields = Self.edited(shown, [.name: " new\n", .picture: "https://example.com/me.png", .website: ""])
    let draft = try #require(try EventDraft.profile(newest, edited: fields, from: shown, createdAt: now))
    #expect(
      draft.content
        == #"{"bot":false,"name":"new","birthday":{"year":1990,"x":[1.50,null]},"lud06":"kept","#
        + #""n":12345678901234567890,"about":"a \"line\"\nand 日本語","picture":"https://example.com/me.png"}"#)
    #expect(draft.kind == 0 && draft.tags == newest.tags)
    #expect(draft.createdAt == now + 501, "an older profile replaces nothing")
    #expect(try EventDraft.profile(newest, edited: shown, from: shown, createdAt: now) == nil)
  }

  /// Another app changed the profile while it was edited here: only what the user changed goes on top of that.
  @Test func whatAnotherAppChangedMeanwhileStays() throws {
    let shown = ProfileFields(Self.profile(#"{"name":"old","about":"old","nip05":"old@example.com"}"#, at: now - 50))
    let newest = Self.profile(#"{"name":"theirs","about":"theirs"}"#)
    let draft = try EventDraft.profile(
      newest, edited: Self.edited(shown, [.about: "mine"]), from: shown, createdAt: now)
    #expect(draft?.content == #"{"name":"theirs","about":"mine"}"#)
  }

  /// An older app's `lud06` takes zaps where there is no `lud16`: it is shown, and goes when the address changes.
  @Test(arguments: [
    (#"{"name":"me","lud16":"old@example.com","lud06":"lnurl1old"}"#, "old@example.com"),
    (#"{"name":"me","lud06":"lnurl1old"}"#, "lnurl1old"),
  ])
  func aChangedLightningAddressLeavesNoOlderOneBehind(content: String, address: String) throws {
    let newest = Self.profile(content)
    let shown = ProfileFields(newest)
    #expect(shown[.lightning] == address)
    for (typed, written) in [("", #"{"name":"me"}"#), ("new@example.com", #"{"name":"me","lud16":"new@example.com"}"#)]
    {
      let edited = Self.edited(shown, [.lightning: typed])
      #expect(try EventDraft.profile(newest, edited: edited, from: shown, createdAt: now)?.content == written)
    }
  }

  @Test func theFirstProfileHoldsWhatWasTyped() throws {
    let fields = Self.edited(ProfileFields(), [.name: "me", .lightning: "me@example.com"])
    let draft = try #require(try EventDraft.profile(nil, edited: fields, from: ProfileFields(), createdAt: now))
    #expect(draft.content == #"{"name":"me","lud16":"me@example.com"}"# && draft.tags.isEmpty && draft.createdAt == now)
  }

  /// A profile the app cannot read may be one another app can: nothing is written over it.
  @Test(arguments: ["not json", "[1]", #"{"name":"a","name":"b"}"#])
  func aProfileThatCannotBeReadIsNotReplaced(_ content: String) {
    let fields = Self.edited(ProfileFields(), [.name: "me"])
    #expect(throws: ComposeRefusal.unreadableProfile) {
      try EventDraft.profile(Self.profile(content), edited: fields, from: ProfileFields(), createdAt: now)
    }
  }

  @Test(arguments: ProfileFields.Field.allCases)
  func aPrivateKeyIsWrittenIntoNoField(_ field: ProfileFields.Field) {
    let fields = Self.edited(ProfileFields(), [field: "https://example.com/" + key])
    #expect(fields.problem(with: field) == .containsPrivateKey)
    #expect(throws: ComposeRefusal.containsPrivateKey) {
      try EventDraft.profile(nil, edited: fields, from: ProfileFields(), createdAt: now)
    }
  }

  /// A key that lost its end is still one: it is refused where it would be published. "nsec1" alone is a word.
  @Test func aDamagedPrivateKeyIsWrittenIntoNoField() {
    let damaged = String(key.prefix(30))
    for field in ProfileFields.Field.allCases {
      let fields = Self.edited(ProfileFields(), [field: "Mine: \(damaged)"])
      #expect(fields.problem(with: field) == .containsPrivateKey, "\(field)")
      #expect(throws: ComposeRefusal.containsPrivateKey, "\(field)") {
        try EventDraft.profile(nil, edited: fields, from: ProfileFields(), createdAt: now)
      }
    }
    let about = Self.edited(ProfileFields(), [.about: "Never post your nsec1qqqq", .website: "nsec1qqqq"])
    #expect(about.problem(with: .about) == nil && about.problem(with: .website) == .containsPrivateKey)
  }

  struct Entry: Sendable {
    let field: ProfileFields.Field
    let text: String
    var problem: ProfileFields.Problem?
  }

  @Test(arguments: [
    Entry(field: .picture, text: "https://example.com/me.png"),
    Entry(field: .picture, text: "http://example.com/me.png", problem: .notHTTPS),
    Entry(field: .banner, text: "example.com/me.png", problem: .notHTTPS),
    Entry(field: .banner, text: "https://10.0.0.1/me.png", problem: .notHTTPS),
    Entry(field: .website, text: "https://example.com/a b", problem: .notHTTPS),
    Entry(field: .website, text: ""),
    Entry(field: .nip05, text: "me@example.com"),
    Entry(field: .nip05, text: "me at example", problem: .notAnAddress),
    Entry(field: .nip05, text: "example.com", problem: .notAnAddress),
    Entry(field: .lightning, text: "me+tips@example.com"),
    Entry(field: .lightning, text: "example.com", problem: .notAnAddress),
    Entry(field: .name, text: String(repeating: "n", count: 100)),
    Entry(field: .name, text: String(repeating: "n", count: 101), problem: .tooLong(limit: 100)),
  ])
  func aFieldSaysWhatIsWrongWithIt(_ entry: Entry) {
    #expect(Self.edited(ProfileFields(), [entry.field: entry.text]).problem(with: entry.field) == entry.problem)
  }
}

/// A refused address, put together at run time so the fixture scrub does not read it as test data.
private func refused(_ host: String) -> String { "wss://" + host }

struct RelayListDraftTests {
  static func url(_ name: String) -> String { "wss://relay.example.com/\(name)" }
  static func relay(_ name: String, read: Bool = true, write: Bool = true) -> RelayListEntry {
    RelayListEntry(url: url(name), read: read, write: write)
  }
  static func list(_ tags: [NostrKit.Tag], at time: Int64 = now - 10, content: String = "") -> Event {
    me.sign(createdAt: time, kind: 10_002, tags: tags, content: content)
  }

  /// A relay list is replaced as a whole: other tags, a use the app does not know and what stands behind a use stay.
  @Test func aChangeKeepsEverythingElseInTheList() throws {
    let newest = Self.list(
      [
        ["r", Self.url("a") + "/"], ["alt", "relays"], ["r", Self.url("b"), "read"], ["r", Self.url("c"), "search"],
        ["r", Self.url("b"), "write"], ["r", Self.url("d"), "write", "more"], ["r", Self.url("e")],
      ], at: now + 500, content: "kept")
    let shown = OwnRelays.relays(in: newest)
    #expect(
      shown == [
        RelayListEntry(url: Self.url("a") + "/", read: true, write: true), Self.relay("b"),
        Self.relay("d", read: false), Self.relay("e"),
      ])
    let edited = [
      RelayListEntry(url: Self.url("a") + "/", read: false, write: true), Self.relay("b"), Self.relay("d"),
      Self.relay("f", write: false),
    ]
    let draft = try #require(try EventDraft.relayList(newest, edited: edited, from: shown, createdAt: now))
    #expect(
      draft.tags == [
        ["r", Self.url("a") + "/", "write"], ["alt", "relays"], ["r", Self.url("b"), "read"],
        ["r", Self.url("c"), "search"], ["r", Self.url("b"), "write"], ["r", Self.url("d"), "read", "more"],
        ["r", Self.url("d"), "write", "more"], ["r", Self.url("f"), "read"],
      ])
    #expect(draft.kind == 10_002 && draft.content == "kept" && draft.createdAt == now + 501)
    #expect(try EventDraft.relayList(newest, edited: shown, from: shown, createdAt: now) == nil)
  }

  /// A relay can have a tag for each use, and each with something of its own behind it, which goes with that use.
  @Test func whatStandsBehindAUseGoesWithThatUse() throws {
    let rest: NostrKit.Tag = ["r", Self.url("b")]
    let newest = Self.list([["r", Self.url("a"), "write", "one"], rest, ["r", Self.url("a"), "read", "two"]])
    let shown = OwnRelays.relays(in: newest)
    #expect(shown == [Self.relay("a"), Self.relay("b")])
    let cases: [(RelayListEntry, NostrKit.Tag)] = [
      (Self.relay("a", write: false), ["r", Self.url("a"), "read", "two"]),
      (Self.relay("a", read: false), ["r", Self.url("a"), "write", "one"]),
    ]
    for (edited, tag) in cases {
      let draft = try EventDraft.relayList(newest, edited: [edited, Self.relay("b")], from: shown, createdAt: now)
      #expect(draft?.tags == [tag, rest])
    }
  }

  /// Another app added a relay and changed one while the list was edited here.
  @Test func whatAnotherAppChangedMeanwhileStays() throws {
    let shown = [Self.relay("a"), Self.relay("b"), Self.relay("c")]
    let newest = Self.list([["r", Self.url("a"), "write"], ["r", Self.url("b")], ["r", Self.url("new")]])
    let draft = try EventDraft.relayList(
      newest, edited: [Self.relay("a"), Self.relay("c"), Self.relay("mine")], from: shown, createdAt: now)
    #expect(draft?.tags == [["r", Self.url("a"), "write"], ["r", Self.url("new")], ["r", Self.url("mine")]])
  }

  /// Without a relay to write to the account is mute, without one to read from nobody reaches it. The app writes to no
  /// local relay and reads from no index relay.
  @Test func aListWithoutARelayToWriteToOrToReadFromIsRefused() throws {
    let list = Self.list([["r", Self.url("a")]])
    let shown = OwnRelays.relays(in: list)
    let local = RelayListEntry(url: refused("localhost:7777"), read: true, write: true)
    let index = RelayListEntry(url: "wss://purplepag.es", read: true, write: true)
    for (edited, refusal) in [
      ([], ComposeRefusal.noWriteRelay), ([Self.relay("a", write: false), local, index], .noWriteRelay),
      ([Self.relay("a", read: false), local, index], .noReadRelay),
    ] {
      #expect(OwnRelays.problem(with: edited) == refusal)
      #expect(throws: refusal) { try EventDraft.relayList(list, edited: edited, from: shown, createdAt: now) }
    }
    // The other app took away the relay that would have been left.
    #expect(throws: ComposeRefusal.noWriteRelay) {
      try EventDraft.relayList(
        list, edited: [Self.relay("b")], from: [Self.relay("a"), Self.relay("b")], createdAt: now)
    }
  }

  @Test func anAddressIsCheckedBeforeItIsAdded() throws {
    let relays = [Self.relay("a")]
    #expect(try OwnRelays.entry("WSS://Relay.Example.com/b", addedTo: relays) == Self.relay("b"))
    for (address, refusal) in [
      ("ws://relay.example.com", OwnRelays.Refusal.unusable), (refused("10.0.0.1"), .unusable),
      ("relay.example.com", .unusable), ("wss://purplepag.es", .index), ("WSS://Relay.Example.com/a", .listed),
      (Self.url(key), .containsPrivateKey), (String(key.prefix(12)), .containsPrivateKey),
      ("nostr:" + key.dropLast(), .containsPrivateKey),
    ] {
      #expect(throws: refusal, "\(address)") { try OwnRelays.entry(address, addedTo: relays) }
    }
    #expect(throws: OwnRelays.Refusal.tooMany) {
      try OwnRelays.entry(Self.url("b"), addedTo: (0..<20).map { Self.relay("relay-\($0)") })
    }
  }
}
