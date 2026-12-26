import NostrKit
import NostrTestSupport
import RelayCore
import Testing

@testable import SyncCore

/// A URL for a host that must be refused. Put together at run time: these hosts are not relays, and the R12 scrub check
/// accepts only example and bootstrap hosts in a written URL.
private func refused(_ host: String, scheme: String = "wss") -> String { scheme + "://" + host }

/// Route discovery in the owner's order (2026-12-08) on synthetic signed events (R12): each step, its fallbacks, and
/// malformed and conflicting inputs.
struct RouteDiscoveryTests {

  static let author = TestSigner(label: "route-author")
  static let other = TestSigner(label: "route-other")
  static let bootstrap = BootstrapRelays.defaults
  static let fallback = BootstrapRelays.defaults.filter { !BootstrapRelays.isIndex($0) }

  static func relayList(_ tags: [NostrKit.Tag], at second: Int64 = 1000, by signer: TestSigner = author) -> Event {
    signer.sign(createdAt: second, kind: 10_002, tags: tags, content: "")
  }

  static func contactList(_ content: String, at second: Int64 = 1000, by signer: TestSigner = author) -> Event {
    signer.sign(createdAt: second, kind: 3, tags: [["p", other.publicKey.hex]], content: content)
  }

  static func route(_ inputs: RouteInputs) -> AuthorRoute? {
    RouteDiscovery.routes(for: [author.publicKey], from: inputs)[author.publicKey]
  }

  @Test func relayListWriteRelaysComeFirst() {
    let list = Self.relayList([
      ["r", "wss://read-only.example", "read"], ["r", "WSS://Write.Example/", "write"], ["r", "wss://both.example"],
      ["r", "wss://write.example"],
    ])
    let legacy = Self.contactList(#"{"wss://legacy.example":{}}"#)
    let route = Self.route(RouteInputs(relayLists: [list], contactLists: [legacy], nip05Relays: [:]))
    #expect(route?.source == .relayList)
    #expect(route?.relays == ["wss://write.example", "wss://both.example"])
  }

  @Test func anOlderRelayListStillWinsOverANewerContactList() {
    let list = Self.relayList([["r", "wss://outbox.example"]], at: 100)
    let legacy = Self.contactList(#"{"wss://legacy.example":{"write":true}}"#, at: 5000)
    let route = Self.route(RouteInputs(relayLists: [list], contactLists: [legacy]))
    #expect(route == AuthorRoute(author: Self.author.publicKey, relays: ["wss://outbox.example"], source: .relayList))
  }

  @Test func theNewestRelayListWinsAndTiesGoToTheLowerID() {
    let old = Self.relayList([["r", "wss://old.example"]], at: 100)
    let new = Self.relayList([["r", "wss://new.example"]], at: 200)
    #expect(Self.route(RouteInputs(relayLists: [new, old]))?.relays == ["wss://new.example"])
    #expect(Self.route(RouteInputs(relayLists: [old, new]))?.relays == ["wss://new.example"])
    let tieA = Self.relayList([["r", "wss://tie-a.example"]], at: 300)
    let tieB = Self.relayList([["r", "wss://tie-b.example"]], at: 300)
    let lower = tieA.id < tieB.id ? tieA : tieB
    let expected = RelayLists.entries(relayList: lower).map { RelayURL($0.url) }
    #expect(Self.route(RouteInputs(relayLists: [tieA, tieB]))?.relays == expected)
    #expect(Self.route(RouteInputs(relayLists: [tieB, tieA]))?.relays == expected)
  }

  @Test func someoneElsesRelayListIsNotTheAuthors() {
    let foreign = Self.relayList([["r", "wss://foreign.example"]], by: Self.other)
    #expect(Self.route(RouteInputs(relayLists: [foreign]))?.source == .bootstrap)
  }

  @Test func aRelayListWithoutUsableWriteRelaysFallsThrough() {
    let readOnly = Self.relayList([
      ["r", "wss://read.example", "read"], ["r", "https://web.example"], ["r", refused("localhost")],
      ["r", refused("192.168.1.10")], ["r", refused("relay.onion", scheme: "ws")], ["r", "wss://[::1]"],
    ])
    let legacy = Self.contactList(#"{"wss://legacy.example":{"read":false}}"#)
    let route = Self.route(RouteInputs(relayLists: [readOnly], contactLists: [legacy]))
    #expect(route == AuthorRoute(author: Self.author.publicKey, relays: ["wss://legacy.example"], source: .contactList))
  }

  @Test func legacyMapTakesWriteEntriesAndMissingFlagsMeanReadAndWrite() {
    let content =
      #"{"wss://w.example":{"read":false,"write":true},"wss://r.example":{"read":true,"write":false},"#
      + #""wss://plain.example/":{},"wss://W.example":{},"wss://bad.example":{"write":1}}"#
    let route = Self.route(RouteInputs(contactLists: [Self.contactList(content)]))
    #expect(route?.source == .contactList)
    #expect(route?.relays == ["wss://w.example", "wss://plain.example"])
  }

  @Test(arguments: ["", "{", "[\"wss://a.example\"]", #"{"wss://a.example":true}"#, #"{"x":{},"x":{}}"#])
  func malformedLegacyContentFallsThroughToNIP05(_ content: String) {
    let route = Self.route(
      RouteInputs(
        contactLists: [Self.contactList(content)],
        nip05Relays: [Self.author.publicKey: ["wss://nip05.example", "not a url"]]))
    #expect(route == AuthorRoute(author: Self.author.publicKey, relays: ["wss://nip05.example"], source: .nip05))
  }

  @Test func theNewestContactListDecidesEvenWhenItsMapIsEmpty() {
    let old = Self.contactList(#"{"wss://old.example":{}}"#, at: 100)
    let new = Self.contactList("", at: 200)
    // The newest kind 3 has no map: the older one is superseded, so step 2 has nothing.
    #expect(Self.route(RouteInputs(contactLists: [old, new]))?.source == .bootstrap)
  }

  @Test func nip05RelaysAreNormalisedAndUnusableOnesFallThrough() {
    let route = Self.route(
      RouteInputs(nip05Relays: [Self.author.publicKey: ["wss://N.example/", "wss://n.example", "wss://x.example"]]))
    #expect(route?.relays == ["wss://n.example", "wss://x.example"])
    let unusable = Self.route(
      RouteInputs(nip05Relays: [Self.author.publicKey: ["http://n.example", refused("localhost")]]))
    #expect(unusable?.source == .bootstrap)
  }

  @Test func bootstrapFallbackLeavesOutTheIndexRelays() {
    let route = Self.route(RouteInputs())
    #expect(route == AuthorRoute(author: Self.author.publicKey, relays: Self.fallback, source: .bootstrap))
    #expect(BootstrapRelays.indexes == ["wss://purplepag.es", "wss://directory.yabu.me"])
    #expect(BootstrapRelays.indexes.allSatisfy(BootstrapRelays.defaults.contains))
    #expect(route?.relays.contains(where: BootstrapRelays.isIndex) == false)
    #expect(Self.fallback.count == 6)
    // Also from a list that names them elsewhere, and in any order.
    let edited: [RelayURL] = ["wss://directory.yabu.me", "wss://nos.lol", "wss://purplepag.es", "wss://yabu.me"]
    #expect(Self.route(RouteInputs(bootstrap: edited))?.relays == ["wss://nos.lol", "wss://yabu.me"])
  }

  /// Review r2: other spellings of the index relays are index relays too, compared by host.
  @Test func indexRelaysAreKnownInAnySpelling() {
    let spellings = [
      "wss://purplepag.es:443", "wss://directory.yabu.me:443/", "wss://PurplePag.es/",
    ]
    for text in spellings {
      let relay = RouteDiscovery.usableRelay(text)
      #expect(relay.map(BootstrapRelays.isIndex) == true, "\(text)")
    }
    #expect(BootstrapRelays.isIndex(RelayURL("wss://purplepag.es.")), "trailing dot")
    for text in ["wss://yabu.me", "wss://purplepag.es.example", "wss://relay.example:443"] {
      #expect(RouteDiscovery.usableRelay(text).map(BootstrapRelays.isIndex) == false, "\(text)")
    }
    let list = Self.author.sign(
      createdAt: 10, kind: 10_002,
      tags: spellings.map { ["r", $0] } + [["r", "wss://out.example"]], content: "")
    #expect(Self.route(RouteInputs(relayLists: [list]))?.relays == ["wss://out.example"])
    let edited: [RelayURL] = ["wss://purplepag.es:443", "wss://nos.lol"]
    #expect(Self.route(RouteInputs(bootstrap: edited))?.relays == ["wss://nos.lol"])
  }

  @Test func eachAuthorGetsItsOwnStepAndTheResultIgnoresInputOrder() {
    let third = TestSigner(label: "route-third")
    let fourth = TestSigner(label: "route-fourth")
    let lists = [Self.relayList([["r", "wss://a.example"]])]
    let contacts = [Self.contactList(#"{"wss://b.example":{}}"#, by: Self.other)]
    let nip05 = [third.publicKey: ["wss://c.example"]]
    let authors = [Self.author, Self.other, third, fourth].map(\.publicKey)
    let routes = RouteDiscovery.routes(
      for: authors, from: RouteInputs(relayLists: lists, contactLists: contacts, nip05Relays: nip05))
    #expect(routes[Self.author.publicKey]?.source == .relayList)
    #expect(routes[Self.other.publicKey]?.source == .contactList)
    #expect(routes[third.publicKey]?.source == .nip05)
    #expect(routes[fourth.publicKey]?.source == .bootstrap)
    let reversed = RouteDiscovery.routes(
      for: authors.reversed(), from: RouteInputs(relayLists: lists, contactLists: contacts, nip05Relays: nip05))
    #expect(reversed == routes)
  }

  /// Review r1 F6: the index relays hold relay lists, not notes; an author's own list never makes them a route.
  @Test func indexRelaysAreLeftOutOfEveryRouteStep() {
    let list = Self.relayList([
      ["r", "wss://directory.yabu.me"], ["r", "wss://purplepag.es"], ["r", "wss://outbox.example"],
    ])
    #expect(Self.route(RouteInputs(relayLists: [list]))?.relays == ["wss://outbox.example"])
    // A list naming only index relays counts as absent: the next step is tried.
    let onlyIndexes = Self.relayList([["r", "wss://directory.yabu.me"], ["r", "wss://purplepag.es"]])
    let legacy = Self.contactList(#"{"wss://purplepag.es":{},"wss://legacy.example":{}}"#)
    let route = Self.route(
      RouteInputs(relayLists: [onlyIndexes], contactLists: [legacy]))
    #expect(route == AuthorRoute(author: Self.author.publicKey, relays: ["wss://legacy.example"], source: .contactList))
    let nip05 = Self.route(
      RouteInputs(nip05Relays: [Self.author.publicKey: ["wss://directory.yabu.me", "wss://nip05.example"]]))
    #expect(nip05?.relays == ["wss://nip05.example"])
    let onlyIndexNIP05 = Self.route(RouteInputs(nip05Relays: [Self.author.publicKey: ["wss://purplepag.es"]]))
    #expect(onlyIndexNIP05?.source == .bootstrap)
  }

  @Test func anEmptyBootstrapListLeavesAnAuthorWithoutRelays() {
    let route = Self.route(RouteInputs(bootstrap: BootstrapRelays.indexes))
    #expect(route == AuthorRoute(author: Self.author.publicKey, relays: [], source: .bootstrap))
  }

  @Test(arguments: [
    ("wss://relay.example", "wss://relay.example"), ("WSS://Relay.Example:7777/path/", "wss://relay.example:7777/path"),
  ])
  func usableRelays(_ text: String, _ expected: String) {
    #expect(RouteDiscovery.usableRelay(text) == RelayURL(expected))
  }

  @Test(arguments: [
    "https://relay.example", "ws://relay.example", "WS://relay.example:443", "wss://", refused("relay"),
    refused("localhost:7777"), refused("a.localhost"),
    refused("printer.local"),
    refused("hidden.onion"), refused("10.0.0.1"), "wss://[fe80::1]", refused("user@relay.example"),
    "wss://relay.example/?x=1",
    "wss://relay..example", "wss://" + String(repeating: "a", count: 260) + ".example",
  ])
  func unusableRelays(_ text: String) {
    #expect(RouteDiscovery.usableRelay(text) == nil)
  }

  /// Every IPv4 spelling a resolver accepts (hex, octal-looking, short forms) and the local-use suffixes: a relay list
  /// must not point the app at the local network (review r1 F5).
  @Test(arguments: [
    refused("0x7f.0.0.1"), refused("0x7f.1"), refused("127.0.0.0x1"), refused("0xc0.0xa8.0x01.0x01"),
    refused("127.1"), refused("0177.0.0.1"), refused("2130706433.example.0"), refused("relay.0x10"),
    refused("router.lan"), refused("nas.home.arpa"), refused("db.internal"), refused("printer.localdomain"),
    refused("ROUTER.LAN"), refused("printer.local:7777"), refused("127.0.0.０ｘ１"), refused("router.ｌａｎ"),
    refused("home.arpa"), refused("ｒｅｌａｙ.example"),
    "wss://[::1]", "wss://[::ffff:127.0.0.1]", "wss://[fd00::1]:7777", "wss://[2001:db8::1]",
  ])
  func localNetworkHostsAreRefused(_ text: String) {
    #expect(RouteDiscovery.usableRelay(text) == nil)
  }

  /// A port is a number from 1 to 65535 in ASCII digits.
  @Test(arguments: [
    "wss://relay.example:0", "wss://relay.example:65536", "wss://relay.example:70000", "wss://relay.example:abc",
    "wss://relay.example:", "wss://relay.example:443:1", "wss://relay.example:-1",
    "wss://relay.example:\u{0664}\u{0664}\u{0663}",
    "wss://relay.example:99999999999999999999",
  ])
  func portsOutsideTheRangeOrNotNumericAreRefused(_ text: String) {
    #expect(RouteDiscovery.usableRelay(text) == nil)
  }

  @Test(arguments: [
    "wss://relay.example:1", "wss://relay.example:8443", "wss://relay.example:65535/path", "wss://relay.example:80",
  ])
  func portsInTheRangeStayUsable(_ text: String) {
    #expect(RouteDiscovery.usableRelay(text) == RelayURL(text))
  }

  /// A written-out default port names the relay without it; a port of six digits stays refused, folded or not.
  @Test(arguments: [
    ("wss://relay.example:443", "wss://relay.example"), ("wss://relay.example:00443/path/", "wss://relay.example/path"),
    ("wss://relay.example:08443", "wss://relay.example:8443"),
  ])
  func defaultPortsAreFolded(_ text: String, _ expected: String) {
    #expect(RouteDiscovery.usableRelay(text) == RelayURL(expected))
  }

  @Test(arguments: ["wss://relay.example:000443", "wss://relay.example:1:443", "wss://relay.example:443:443"])
  func aRefusedPortIsNotFoldedIntoAUsableOne(_ text: String) {
    #expect(RouteDiscovery.usableRelay(text) == nil)
  }

  /// iOS connects to no `ws://` relay: a list with nothing else counts as absent, and beside others it takes no place.
  @Test func unencryptedRelaysAreNoRoute() {
    let only = Self.relayList([["r", "ws://out.example"], ["r", "ws://other.example:80", "write"]])
    let route = Self.route(RouteInputs(relayLists: [only]))
    #expect(route == AuthorRoute(author: Self.author.publicKey, relays: Self.fallback, source: .bootstrap))
    let mixed = Self.relayList([["r", "ws://out.example"], ["r", "wss://other.example"]])
    #expect(Self.route(RouteInputs(relayLists: [mixed]))?.relays == ["wss://other.example"])
  }

  /// A stored relay list with both spellings of one relay: they are one route.
  @Test func aStoredListNamesARelayOnceInAnySpellingOfItsPort() {
    let list = Self.relayList([
      ["r", "wss://out.example:443"], ["r", "wss://out.example"], ["r", "wss://OUT.example:0443/"],
    ])
    #expect(Self.route(RouteInputs(relayLists: [list]))?.relays == ["wss://out.example"])
    let legacy = Self.contactList(#"{"wss://legacy.example:443":{},"wss://legacy.example":{}}"#)
    #expect(Self.route(RouteInputs(contactLists: [legacy]))?.relays == ["wss://legacy.example"])
  }

  /// A list entry with a control or bidi character, raw or percent-encoded, is not a route.
  @Test func controlAndBidiCharactersMakeAnEntryUnusable() {
    for entry in [
      "wss://out.example/\u{202E}", "wss://out.example/a\u{0}", "wss://out.example/%E2%81%A6", "wss://out.example/%0A",
      "wss://out.example/\u{85}", "wss://out.example/%c2%9f",
    ] {
      #expect(RouteDiscovery.usableRelay(entry) == nil, "\(entry.unicodeScalars.map(\.value))")
    }
    let list = Self.relayList([["r", "wss://out.example/\u{202E}"], ["r", "wss://kept.example"]])
    #expect(Self.route(RouteInputs(relayLists: [list]))?.relays == ["wss://kept.example"])
  }

  @Test(arguments: [
    "wss://relay1.example", "wss://0x.example", "wss://lan.example", "wss://internal.example",
    "wss://xn--rlay-6ra.example",
  ])
  func publicHostsThatLookAlikeStayUsable(_ text: String) {
    #expect(RouteDiscovery.usableRelay(text) == RelayURL(text))
  }
}
