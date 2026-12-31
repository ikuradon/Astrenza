import NostrKit
import RelayCore
import StoreCore

/// The default bootstrap relays (decision 0002, R10): used for discovery only, and as the last route for authors with no
/// relay list of their own (without the index relays, which serve relay lists, not notes).
public enum BootstrapRelays {
  public static let defaults: [RelayURL] = [
    "wss://yabu.me", "wss://relay-jp.nostr.wirednet.jp", "wss://r.kojira.io", "wss://relay.damus.io", "wss://nos.lol",
    "wss://relay.primal.net", "wss://purplepag.es", "wss://directory.yabu.me",
  ].map(RelayURL.init)

  /// The index relays, in the order discovery asks them: purplepag.es, then directory.yabu.me for its misses (owner
  /// decision 2026-12-08, from the S1 measurement). They are asked for kind 10002, 3 and 0 and never read as a route.
  public static let indexes: [RelayURL] = ["wss://purplepag.es", "wss://directory.yabu.me"].map(RelayURL.init)

  /// Any spelling of an index relay counts (review r2): compared by host, whatever the scheme, port or path.
  public static func isIndex(_ relay: RelayURL) -> Bool { indexHosts.contains(host(relay)) }

  /// The index relay among `relays` spelled for `index`, first one wins.
  public static func spelling(of index: RelayURL, in relays: [RelayURL]) -> RelayURL? {
    relays.first { host($0) == host(index) }
  }

  private static let indexHosts = Set(indexes.map(host))

  /// The host of a relay URL: lowercased, without scheme, port, path or a trailing dot.
  static func host(_ relay: RelayURL) -> String {
    let text = relay.string.lowercased()
    let afterScheme = text.firstRange(of: "://").map { text[$0.upperBound...] } ?? text[...]
    let authority = afterScheme.prefix { $0 != "/" }
    var host = authority.hasPrefix("[") ? authority.prefix { $0 != "]" } : authority.prefix { $0 != ":" }
    while host.hasSuffix(".") { host.removeLast() }
    return String(host)
  }

  /// The bootstrap relays an author without a relay list is read from: the list without the index relays.
  public static func fallback(_ bootstrap: [RelayURL]) -> [RelayURL] {
    RouteDiscovery.unique(bootstrap.filter { !isIndex($0) })
  }
}

/// Where an author's route came from, in the order the router tries them (owner decision 2026-12-08).
public enum RouteSource: Int, Hashable, Comparable, Sendable, CustomStringConvertible {
  /// The write relays of the author's kind 10002 relay list (NIP-65).
  case relayList
  /// The write relays of the legacy relay map in the author's kind 3 content (NIP-02).
  case contactList
  /// The `relays` of the author's verified NIP-05 document.
  case nip05
  /// The bootstrap relays (without the index relays).
  case bootstrap

  public static func < (lhs: RouteSource, rhs: RouteSource) -> Bool { lhs.rawValue < rhs.rawValue }

  public var description: String {
    switch self {
    case .relayList: "kind 10002"
    case .contactList: "kind 3"
    case .nip05: "NIP-05"
    case .bootstrap: "bootstrap"
    }
  }
}

/// The relays one followed author is read from, and where that list came from (kept for relay diagnostics).
public struct AuthorRoute: Hashable, Sendable {
  public let author: PublicKey
  /// Normalised and validated, each once, in the order the source lists them.
  public let relays: [RelayURL]
  public let source: RouteSource

  public init(author: PublicKey, relays: [RelayURL], source: RouteSource) {
    self.author = author
    self.relays = relays
    self.source = source
  }
}

/// What the router reads: events from the store (verified before they were stored) and NIP-05 results. The NIP-05
/// lookup itself (HTTP, redirects refused, the name checked against the key) is the shell's; here its result is an
/// input: the `relays` the verified document lists for the key.
public struct RouteInputs: Hashable, Sendable {
  /// Kind 10002 events (any authors, any number per author).
  public var relayLists: [Event]
  /// Kind 3 events (any authors, any number per author).
  public var contactLists: [Event]
  /// The relays of each key's verified NIP-05 document. A key whose lookup failed or did not verify has no entry.
  public var nip05Relays: [PublicKey: [String]]
  /// The bootstrap relays as configured (the index relays are dropped for routes).
  public var bootstrap: [RelayURL]

  public init(
    relayLists: [Event] = [], contactLists: [Event] = [], nip05Relays: [PublicKey: [String]] = [:],
    bootstrap: [RelayURL] = BootstrapRelays.defaults
  ) {
    self.relayLists = relayLists
    self.contactLists = contactLists
    self.nip05Relays = nip05Relays
    self.bootstrap = bootstrap
  }
}

/// Route discovery per author (owner decision 2026-12-08, plan 5.2), the first step that gives at least one usable
/// relay wins:
///
/// 1. the write relays of the author's newest kind 10002, whenever one exists, even if it is older than the kind 3;
/// 2. else the legacy relay map in the author's newest kind 3 content: entries with `write` true (a missing flag means
///    read and write); malformed content is ignored;
/// 3. else the relays of the author's verified NIP-05 document;
/// 4. else the bootstrap relays, without the index relays (purplepag.es, directory.yabu.me).
///
/// Every URL is normalised and validated (`usableRelay`), and the index relays are left out of every step: they hold
/// relay lists, not notes, so they are never a read route (owner decision 2026-12-08). A list whose entries are all
/// unusable counts as absent, so the next step is tried. Pure and deterministic: the same inputs give the same routes, whatever their order.
public enum RouteDiscovery {
  public static func routes(for authors: [PublicKey], from inputs: RouteInputs) -> [PublicKey: AuthorRoute] {
    let relayLists = newest(inputs.relayLists, kind: RelayLists.relayListKind)
    let contactLists = newest(inputs.contactLists, kind: RelayLists.contactListKind)
    let fallback = BootstrapRelays.fallback(inputs.bootstrap)
    var routes: [PublicKey: AuthorRoute] = [:]
    for author in authors {
      let candidates: [(RouteSource, [RelayURL])] = [
        (.relayList, writeRelays(relayLists[author].map(RelayLists.entries(relayList:)) ?? [])),
        (.contactList, writeRelays(contactLists[author].flatMap(RelayLists.legacyEntries(contactList:)) ?? [])),
        (
          .nip05,
          unique((inputs.nip05Relays[author] ?? []).compactMap(usableRelay)).filter { !BootstrapRelays.isIndex($0) }
        ),
        (.bootstrap, fallback),
      ]
      let (source, relays) = candidates.first { !$0.1.isEmpty } ?? (.bootstrap, [])
      routes[author] = AuthorRoute(author: author, relays: relays, source: source)
    }
    return routes
  }

  /// The newest event of the kind per author (NIP-01: newer `created_at`, then the lower id).
  public static func newest(_ events: [Event], kind: Int) -> [PublicKey: Event] {
    var newest: [PublicKey: Event] = [:]
    for event in events where event.kind == kind {
      if let stored = newest[event.pubkey], !ReplaceableKey.replaces(event, stored) { continue }
      newest[event.pubkey] = event
    }
    return newest
  }

  /// The usable write relays of a list, without the index relays (they hold relay lists, not notes).
  static func writeRelays(_ entries: [RelayListEntry]) -> [RelayURL] {
    unique(entries.filter(\.write).compactMap { usableRelay($0.url) }.filter { !BootstrapRelays.isIndex($0) })
  }

  static func unique(_ relays: [RelayURL]) -> [RelayURL] {
    var seen: Set<RelayURL> = []
    return relays.filter { seen.insert($0).inserted }
  }

  /// A relay URL a route may name: `RelayURL(normalizing:)` (lower-cased scheme and host, no user info, query or
  /// fragment, no trailing slash), `wss` only, since iOS refuses an unencrypted connection (App Transport Security)
  /// and a list of such relays would leave its author without a route, at most 256 bytes, a port (when given) from 1
  /// to 65535 in ASCII digits, and a public host name (a relay list must not point the app at the local network).
  /// Refused: IPv6 literals; a host whose last label is all digits or starts with `0x` (every IPv4 spelling a resolver
  /// accepts, hex and short forms included, ends in such a label); a host with a character outside ASCII; single-label
  /// hosts; `localhost` and the local-use names `.localhost`, `.local`, `.localdomain`, `.lan`, `.home.arpa` (and
  /// `home.arpa` itself), `.internal` and `.onion`.
  public static func usableRelay(_ text: String) -> RelayURL? {
    guard text.utf8.count <= 256, let relay = RelayURL(normalizing: text), relay.string.hasPrefix("wss://") else {
      return nil
    }
    let afterScheme = relay.string.split(separator: "/", maxSplits: 3, omittingEmptySubsequences: false)
    guard afterScheme.count >= 3 else { return nil }
    let authority = afterScheme[2]
    if authority.hasPrefix("[") { return nil }
    let hostAndPort = authority.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
    let host = String(hostAndPort[0])
    if hostAndPort.count == 2 {
      // A port is 1-65535 in ASCII digits.
      let port = hostAndPort[1]
      guard (1...5).contains(port.count), port.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(port),
        (1...65_535).contains(number)
      else { return nil }
    }
    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    // An ASCII host only: Foundation maps full-width and other compatibility spellings to ASCII (`127.0.0.０ｘ１` connects
    // to 127.0.0.1), so an internationalised host must arrive in its `xn--` form.
    guard host.allSatisfy(\.isASCII), labels.count >= 2, labels.allSatisfy({ !$0.isEmpty }), let last = labels.last,
      !last.allSatisfy(\.isNumber), !last.hasPrefix("0x"), host != "localhost",
      !localSuffixes.contains(where: { host.hasSuffix($0) || host == $0.dropFirst() })
    else { return nil }
    return relay
  }

  /// Whether `host` is a public host name by the rule of `usableRelay(_:)`, as written: the name is not resolved. Loads
  /// over HTTP (NIP-05 documents, images) also check the addresses it resolves to (`verdict(forHost:resolver:)`).
  public static func isPublicHost(_ host: String) -> Bool {
    usableRelay("wss://" + host) != nil
  }

  /// Names for the local network or outside the public DNS.
  static let localSuffixes = [".localhost", ".local", ".localdomain", ".lan", ".home.arpa", ".internal", ".onion"]
}
