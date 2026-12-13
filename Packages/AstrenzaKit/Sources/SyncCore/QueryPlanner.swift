import NostrKit
import RelayCore

/// What a query asks the relays for (decision 0005, section 2): a NIP-01 filter without `since`, `until` and `limit`,
/// the window it pages, and how many pages each relay may take. The kinds are the fetched ones, companions included
/// (kind 5 with an author's notes). Tag values and the search text compare by their UTF-8 bytes, as in `FilterShape`.
public struct QuerySpec: Hashable, Sendable {
  /// The authors read; none for a query by tags alone.
  public var authors: [PublicKey]
  public var kinds: [Int]
  public var tags: [String: [String]]
  /// A NIP-50 search: its order is the relay's, and it records nothing (decision 0005, section 4).
  public var search: String?
  /// The newest second paged (inclusive); `nil` for the time the query starts.
  public var until: Int64?
  /// The oldest second paged (inclusive).
  public var since: Int64
  /// Requests one relay's range may send: a newest page and its confirmation when 2, like a resume.
  public var pages: Int
  /// False for a lookup of replaceable events (a profile's lists): it records no shape and no coverage, and pages from
  /// the top of its window whatever the coverage says, since a replaceable lookup is not coverage (decision 0005,
  /// section 2): an older visit's claim would make the next open skip the newest version.
  public var recordsCoverage: Bool

  public init(
    authors: [PublicKey], kinds: [Int], tags: [String: [String]] = [:], search: String? = nil, until: Int64? = nil,
    since: Int64 = 0, pages: Int = 2, recordsCoverage: Bool = true
  ) {
    self.authors = authors
    self.kinds = kinds
    self.tags = tags
    self.search = search
    self.until = until
    self.since = since
    self.pages = pages
    self.recordsCoverage = recordsCoverage
  }

  /// The filter one relay is asked for these authors (all of the spec's when `nil`).
  func filter(authors: [PublicKey]? = nil) -> Filter {
    let named = authors ?? self.authors
    return Filter(authors: named.isEmpty ? nil : named, kinds: kinds, tagValues: tags)
  }

  /// Tag names and values as bytes: relays compare them so, and Swift's `String ==` would make a precomposed and a
  /// decomposed hashtag one spec sharing one fetch, so one of them would never be asked for.
  private var tagBytes: [[UInt8]: [[UInt8]]] {
    var bytes: [[UInt8]: [[UInt8]]] = [:]
    for (name, values) in tags { bytes[Array(name.utf8)] = values.map { Array($0.utf8) } }
    return bytes
  }

  public static func == (lhs: QuerySpec, rhs: QuerySpec) -> Bool {
    lhs.authors == rhs.authors && lhs.kinds == rhs.kinds && lhs.tagBytes == rhs.tagBytes
      && lhs.search.map { Array($0.utf8) } == rhs.search.map { Array($0.utf8) } && lhs.until == rhs.until
      && lhs.since == rhs.since && lhs.pages == rhs.pages && lhs.recordsCoverage == rhs.recordsCoverage
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(authors)
    hasher.combine(kinds)
    hasher.combine(tagBytes)
    hasher.combine(search.map { Array($0.utf8) })
    hasher.combine(until)
    hasher.combine(since)
    hasher.combine(pages)
    hasher.combine(recordsCoverage)
  }
}

/// Which relays a query reads (decision 0005, section 2, "Relay choice"; owner decision 9), pure. Each author is read
/// from the write relays of its stored kind 10002, else of the relay map in its stored kind 3, else the relays the home
/// plan reads it from, else the account's own read relays; a query without authors from the own read relays. In "own
/// relays" mode every query reads only the own read relays, and what is not there stays not found. Never an index
/// relay, a relay that cannot serve the account or a degraded one; at most `relayLimit` per author (fewer in mobile
/// data mode), relays with an open session first, then in their list's order. Relay lists are untrusted: every URL
/// passed the relay URL and public-host rules when the route was read (`RouteDiscovery`).
public enum QueryPlanner {
  public static let relayLimit = 3
  public static let mobileDataRelayLimit = 2
  public static let pageLimit = 50
  public static let mobileDataPageLimit = 20

  public struct Input: Hashable, Sendable {
    public var authors: [PublicKey]
    /// Stored kind 10002 and kind 3 events (any authors; the newest of each author counts).
    public var lists: [Event]
    /// The relays the home plan reads each author from.
    public var homeRelays: [PublicKey: [RelayURL]]
    public var ownReadRelays: [RelayURL]
    public var mode: ReadMode
    public var mobileData: Bool
    public var open: Set<RelayURL>
    /// Relays not to read now: those that cannot serve the account, and degraded ones.
    public var unavailable: Set<RelayURL>

    public init(
      authors: [PublicKey], lists: [Event] = [], homeRelays: [PublicKey: [RelayURL]] = [:],
      ownReadRelays: [RelayURL] = [], mode: ReadMode = .outbox, mobileData: Bool = false, open: Set<RelayURL> = [],
      unavailable: Set<RelayURL> = []
    ) {
      self.authors = authors
      self.lists = lists
      self.homeRelays = homeRelays
      self.ownReadRelays = ownReadRelays
      self.mode = mode
      self.mobileData = mobileData
      self.open = open
      self.unavailable = unavailable
    }
  }

  /// The relays and the authors each is asked for, in the order the relays were first chosen.
  public static func plan(_ input: Input) -> [(relay: RelayURL, authors: [PublicKey])] {
    var order: [RelayURL] = []
    var authors: [RelayURL: [PublicKey]] = [:]
    let readers = input.authors.isEmpty ? [nil] : OutboxPlanner.uniqueKeys(input.authors).map(Optional.some)
    for author in readers {
      for relay in relays(for: author, input) {
        if authors[relay] == nil { order.append(relay) }
        if let author { authors[relay, default: []].append(author) } else { authors[relay] = [] }
      }
    }
    return order.map { ($0, authors[$0] ?? []) }
  }

  /// The relays `author` is read from (a query without authors when `nil`).
  public static func relays(for author: PublicKey?, _ input: Input) -> [RelayURL] {
    let steps: [[RelayURL]]
    if input.mode == .ownRelays || author == nil {
      steps = [input.ownReadRelays]
    } else if let author {
      steps = [writeRelays(of: author, lists: input.lists), input.homeRelays[author] ?? [], input.ownReadRelays]
    } else {
      steps = []
    }
    let candidates = steps.map { step in
      RouteDiscovery.unique(step.filter { !BootstrapRelays.isIndex($0) && !input.unavailable.contains($0) })
    }
    let chosen = candidates.first { !$0.isEmpty } ?? []
    let limit = input.mobileData ? mobileDataRelayLimit : relayLimit
    return Array((chosen.filter { input.open.contains($0) } + chosen.filter { !input.open.contains($0) }).prefix(limit))
  }

  /// The write relays of the author's newest stored kind 10002, else of the relay map in its newest kind 3 (route
  /// steps 1 and 2; empty when neither names a usable relay).
  public static func writeRelays(of author: PublicKey, lists: [Event]) -> [RelayURL] {
    let inputs = RouteInputs(
      relayLists: lists.filter { $0.pubkey == author && $0.kind == RelayLists.relayListKind },
      contactLists: lists.filter { $0.pubkey == author && $0.kind == RelayLists.contactListKind }, bootstrap: [])
    guard let route = RouteDiscovery.routes(for: [author], from: inputs)[author],
      route.source == .relayList || route.source == .contactList
    else { return [] }
    return route.relays
  }
}
