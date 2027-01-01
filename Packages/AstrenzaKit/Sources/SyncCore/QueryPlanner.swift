import AstrenzaCore
import NostrKit
import RelayCore

/// What a query asks the relays for (decision 0005, section 2): a NIP-01 filter without `since`, `until` and `limit`,
/// the window it pages, and how many pages each relay may take. The kinds are the fetched ones, companions included
/// (kind 5 with an author's notes). Tag values and the search text compare by their UTF-8 bytes, as in `FilterShape`.
public struct QuerySpec: Hashable, Sendable {
  /// The authors read; none for a query by tags alone.
  public var authors: [PublicKey]
  /// For a query without authors: the people it looks for answers to. The relays they read from are asked too, since
  /// an answer is written there (NIP-65), often to none of the account's own relays.
  public var recipients: [PublicKey] = []
  /// More of them, however many: of the relays they read, the few most of them share are asked too
  /// (`QueryPlanner.extras`). What only such a relay would have had is not counted as missing when it stays silent.
  public var others: [PublicKey] = []
  /// Relays where what is looked for was seen, or that a link or a tag names: a few of them are asked, as those of
  /// `others` are.
  public var hints: [RelayURL] = []
  public var kinds: [Int]
  public var tags: [String: [String]]
  /// A NIP-50 search: its order is the relay's, and it records nothing (decision 0005, section 4). Each relay answers
  /// one request, whatever `pages` says, and `relays` names them: the words go to nobody else.
  public var search: String?
  /// The newest second paged (inclusive); `nil` for the time the query starts.
  public var until: Int64?
  /// The oldest second paged (inclusive).
  public var since: Int64
  /// Requests one relay's range may send: a newest page and its confirmation when 2, like a resume.
  public var pages: Int
  /// Events a page asks for; `nil`: `QueryPlanner.pageLimit`, for a screen that waits for the first ones.
  public var pageSize: Int?
  /// False for a lookup of replaceable events (a profile's lists): it records no shape and no coverage, and pages from
  /// the top of its window whatever the coverage says, since a replaceable lookup is not coverage (decision 0005,
  /// section 2): an older visit's claim would make the next open skip the newest version.
  public var recordsCoverage: Bool
  /// For a caller that picks the window from the coverage itself (`queryCoverage`): all of it is asked for, also where it
  /// is covered, since an event can reach a relay long after its date. A second that holds more than a page is passed:
  /// anybody can fill one, and it must not hide what is older.
  public var asksAgain = false
  /// Asks exactly these relays, whatever the reading mode, mobile data and what is known of them: for an answer that
  /// counts only when these gave it. `nil`: the planner chooses.
  public var relays: [RelayURL]?
  /// Asks the account's own read relays about these authors, and none that they write to: for what the same query without
  /// this did not find. In "own relays" mode that one asked them already, and this one asks nobody.
  public var asksOwnRelays = false
  /// For lists of the account's own (`ownLists`): asks every relay it writes to or reads from, in every mode, since any
  /// one of them may be the only one with the newest version.
  public var asksEveryOwnRelay = false
  /// How long a relay may take; `nil`: `SyncConfig.queryTimeLimit`.
  public var timeLimit: Interval?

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
    return Filter(authors: named.isEmpty ? nil : named, kinds: kinds, tagValues: tags, search: search)
  }

  /// Tag names and values as bytes: relays compare them so, and Swift's `String ==` would make a precomposed and a
  /// decomposed hashtag one spec sharing one fetch, so one of them would never be asked for.
  private var tagBytes: [[UInt8]: [[UInt8]]] {
    var bytes: [[UInt8]: [[UInt8]]] = [:]
    for (name, values) in tags { bytes[Array(name.utf8)] = values.map { Array($0.utf8) } }
    return bytes
  }

  public static func == (lhs: QuerySpec, rhs: QuerySpec) -> Bool {
    lhs.authors == rhs.authors && lhs.recipients == rhs.recipients && lhs.others == rhs.others
      && lhs.hints == rhs.hints && lhs.kinds == rhs.kinds && lhs.tagBytes == rhs.tagBytes
      && lhs.search.map { Array($0.utf8) } == rhs.search.map { Array($0.utf8) } && lhs.until == rhs.until
      && lhs.since == rhs.since && lhs.pages == rhs.pages && lhs.pageSize == rhs.pageSize
      && lhs.recordsCoverage == rhs.recordsCoverage && lhs.asksAgain == rhs.asksAgain && lhs.relays == rhs.relays
      && lhs.asksOwnRelays == rhs.asksOwnRelays && lhs.asksEveryOwnRelay == rhs.asksEveryOwnRelay
      && lhs.timeLimit == rhs.timeLimit
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(authors)
    hasher.combine(recipients)
    hasher.combine(others)
    hasher.combine(hints)
    hasher.combine(kinds)
    hasher.combine(tagBytes)
    hasher.combine(search.map { Array($0.utf8) })
    hasher.combine(until)
    hasher.combine(since)
    hasher.combine(pages)
    hasher.combine(pageSize)
    hasher.combine(recordsCoverage)
    hasher.combine(asksAgain)
    hasher.combine(relays)
    hasher.combine(asksOwnRelays)
    hasher.combine(asksEveryOwnRelay)
    hasher.combine(timeLimit)
  }
}

/// Which relays a query reads (decision 0005, section 2, "Relay choice"; owner decision 9), pure. Each author is read
/// from the write relays of its stored kind 10002, else of the relay map in its stored kind 3, else the relays the home
/// plan reads it from, else the account's own read relays; a query without authors from the own read relays, then from
/// those its recipients read (the read relays of their stored kind 10002, else of the relay map in their kind 3). In
/// "own relays" mode every query reads only the own read relays, and what is not there stays not found. Never an index
/// relay, a relay that cannot serve the account or a degraded one; at most `relayLimit` per person (fewer in mobile
/// data mode), relays with an open session first, then in their list's order; `ownRelayLimit` of the own read relays
/// where only they are asked: for a query that names nobody (a hashtag's), for one that wants them
/// (`QuerySpec.asksOwnRelays`), and for every one in "own relays" mode. The account's own lists have a rule of their own
/// (`ownListRelays`). A few more relays may be asked beside these (`extras`). Relay lists are untrusted: every URL passed
/// the relay URL and public-host rules when the route was read (`RouteDiscovery`).
public enum QueryPlanner {
  public static let relayLimit = 3
  public static let mobileDataRelayLimit = 2
  /// Of the account's own read relays, where nobody else is asked: what only one of them holds would else never show.
  public static let ownRelayLimit = 8
  public static let mobileDataOwnRelayLimit = 3
  public static let pageLimit = 50
  public static let mobileDataPageLimit = 20
  /// Relays that `QuerySpec.others` read, and those of `QuerySpec.hints`, asked beside the others.
  public static let otherRelayLimit = 4
  public static let hintRelayLimit = 2

  public struct Input: Hashable, Sendable {
    public var authors: [PublicKey]
    /// `QuerySpec.recipients`.
    public var recipients: [PublicKey] = []
    /// `QuerySpec.others` and `QuerySpec.hints`.
    public var others: [PublicKey] = []
    public var hints: [RelayURL] = []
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
    /// `QuerySpec.asksOwnRelays`.
    public var asksOwnRelays: Bool
    /// `QuerySpec.asksEveryOwnRelay`.
    public var asksEveryOwnRelay = false

    public init(
      authors: [PublicKey], lists: [Event] = [], homeRelays: [PublicKey: [RelayURL]] = [:],
      ownReadRelays: [RelayURL] = [], mode: ReadMode = .outbox, mobileData: Bool = false, open: Set<RelayURL> = [],
      unavailable: Set<RelayURL> = [], asksOwnRelays: Bool = false
    ) {
      self.authors = authors
      self.lists = lists
      self.homeRelays = homeRelays
      self.ownReadRelays = ownReadRelays
      self.mode = mode
      self.mobileData = mobileData
      self.open = open
      self.unavailable = unavailable
      self.asksOwnRelays = asksOwnRelays
    }
  }

  /// The relays and the authors each is asked for, in the order the relays were first chosen.
  public static func plan(_ input: Input) -> [(relay: RelayURL, authors: [PublicKey])] {
    if input.asksEveryOwnRelay, let account = input.authors.first {
      return ownListRelays(of: account, input).map { ($0, input.authors) }
    }
    if input.asksOwnRelays {
      var own = input
      own.authors = []
      return input.mode == .ownRelays ? [] : relays(for: nil, own).map { ($0, input.authors) }
    }
    var order: [RelayURL] = []
    var authors: [RelayURL: [PublicKey]] = [:]
    let readers = input.authors.isEmpty ? [nil] : OutboxPlanner.uniqueKeys(input.authors).map(Optional.some)
    for author in readers {
      for relay in relays(for: author, input) {
        if authors[relay] == nil { order.append(relay) }
        if let author { authors[relay, default: []].append(author) } else { authors[relay] = [] }
      }
    }
    if input.authors.isEmpty, input.mode != .ownRelays {
      for recipient in OutboxPlanner.uniqueKeys(input.recipients) {
        for relay in limited(readRelays(of: recipient, lists: input.lists), input) where authors[relay] == nil {
          order.append(relay)
          authors[relay] = []
        }
      }
    }
    return order.map { ($0, authors[$0] ?? []) }
  }

  /// The relays asked beside `planned`, for a query without authors: those most of its `others` read, then its hints,
  /// the open ones first. None in "own relays" mode, and none in mobile data mode.
  public static func extras(_ input: Input, beside planned: [RelayURL]) -> [RelayURL] {
    guard input.authors.isEmpty, input.mode != .ownRelays, !input.mobileData else { return [] }
    var readers: [RelayURL: Int] = [:]
    for person in OutboxPlanner.uniqueKeys(input.others) {
      for relay in limited(readRelays(of: person, lists: input.lists), input) { readers[relay, default: 0] += 1 }
    }
    let ranked = readers.keys.filter { !planned.contains($0) }.sorted { lhs, rhs in
      if readers[lhs] != readers[rhs] { return readers[lhs, default: 0] > readers[rhs, default: 0] }
      let (left, right) = (input.open.contains(lhs), input.open.contains(rhs))
      return left != right ? left : lhs < rhs
    }
    let shared = Array(ranked.prefix(otherRelayLimit))
    let hinted = limited(input.hints.compactMap { RouteDiscovery.usableRelay($0.string) }, input)
    return shared + hinted.filter { !planned.contains($0) && !shared.contains($0) }.prefix(hintRelayLimit)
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
    return steps.lazy.map { limited($0, input) }.first { !$0.isEmpty } ?? []
  }

  /// The usable ones among `relays`, those with an open session first, up to the limit.
  private static func limited(_ relays: [RelayURL], _ input: Input) -> [RelayURL] {
    let usable = RouteDiscovery.unique(
      relays.filter { !BootstrapRelays.isIndex($0) && !input.unavailable.contains($0) })
    let onlyOwn = input.mode == .ownRelays || input.authors.isEmpty && input.recipients.isEmpty
    let limit =
      switch (onlyOwn, input.mobileData) {
      case (false, false): relayLimit
      case (false, true): mobileDataRelayLimit
      case (true, false): ownRelayLimit
      case (true, true): mobileDataOwnRelayLimit
      }
    return Array((usable.filter { input.open.contains($0) } + usable.filter { !input.open.contains($0) }).prefix(limit))
  }

  /// The relays `reader` reads what is written to them from: the read relays of the newest stored kind 10002, else of
  /// the relay map in the newest kind 3 (empty when neither names a usable relay).
  public static func readRelays(of reader: PublicKey, lists: [Event]) -> [RelayURL] {
    let lists = lists.filter { $0.pubkey == reader }
    let relayList = RouteDiscovery.newest(lists, kind: RelayLists.relayListKind)[reader]
    let contactList = RouteDiscovery.newest(lists, kind: RelayLists.contactListKind)[reader]
    let steps = [
      relayList.map(RelayLists.entries(relayList:)) ?? [],
      contactList.flatMap(RelayLists.legacyEntries(contactList:)) ?? [],
    ]
    return steps.lazy.map { entries in
      RouteDiscovery.unique(entries.filter(\.read).compactMap { RouteDiscovery.usableRelay($0.url) })
    }.first { !$0.isEmpty } ?? []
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
