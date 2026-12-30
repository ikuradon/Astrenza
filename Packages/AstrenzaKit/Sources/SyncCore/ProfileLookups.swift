import AstrenzaCore
import NostrKit
import RelayCore

/// How a kind 0 lookup ended for the authors it asked for. One in neither set: nobody answered (no relay to ask, a
/// refusal, the deadline), which says nothing about their profile.
public struct ProfileLookupResult: Hashable, Sendable {
  /// The store holds their profile.
  public var found: Set<PublicKey>
  /// It does not, and a relay answered (EOSE) without it.
  public var notFound: Set<PublicKey>
  /// A relay answered about them. One found may be in the store from before while nobody answered.
  public var answered: Set<PublicKey>

  /// `answered`: `nil` says those of both.
  public init(found: Set<PublicKey> = [], notFound: Set<PublicKey> = [], answered: Set<PublicKey>? = nil) {
    self.found = found
    self.notFound = notFound
    self.answered = answered ?? found.union(notFound)
  }
}

/// The resolvers' kind 0 lookups (decision 0002, "Resolvers"): which relays are asked for which authors, and when a
/// lookup ended. Pure (R1); the sync shell submits the requests and feeds back their ends. What the relays send is
/// verified and written to the store like any event, and reaches the timeline through the store's feed.
///
/// - An author is asked on the relays the home plan reads it from that are open now (at most `relaysPerAuthor`), else
///   on the account's own read relays that are open. No session opens for a lookup: lookups never change the relay
///   budget or the socket cap. Whom these relays have nothing of waits for a turn on the index relays (`IndexLookups`).
/// - One request per relay, its authors sorted, `limit` one event per author (a relay keeps one kind 0 per author).
/// - A lookup ends when every request of it ended, however it ended; one that has no relay to ask ends at once.
/// - A lookup ends at `deadline` at the latest, and its requests still running are cancelled: a request can wait
///   behind the live stream for the only slot of a one-slot relay, which frees only after a CLOSE.
///
/// The outbox looks up the relay lists of the people it writes to with the same bookkeeping (`init(kind:prefix:)`), on
/// index relays and with a limit of its own (decision 0002, "Outbox").
public struct ProfileLookups: Hashable, Sendable {
  public static let relaysPerAuthor = 2
  public static let requestPrefix = "profile-"
  public static let deadline: Interval = .seconds(15)

  /// The requests of each running lookup, by its number.
  public private(set) var running: [Int: Set<RequestID>] = [:]
  private var lookupOf: [RequestID: Int] = [:]
  private var relayOf: [RequestID: RelayURL] = [:]
  private var authorsOf: [RequestID: [PublicKey]] = [:]
  /// The authors a relay answered about, by lookup, until they are taken (`takeAnswered(_:)`).
  private var answered: [Int: Set<PublicKey>] = [:]
  private var nextLookup = 0
  private var nextRequest = 0
  private let kind: Int
  private let prefix: String

  public init(kind: Int = 0, prefix: String = requestPrefix) {
    self.kind = kind
    self.prefix = prefix
  }

  public static func isLookup(_ id: RequestID) -> Bool { id.raw.hasPrefix(requestPrefix) }

  /// The request belongs to this value's lookups, by its name.
  public func asks(_ id: RequestID) -> Bool { id.raw.hasPrefix(prefix) }

  /// The relays with a request running.
  public var relays: Set<RelayURL> { Set(relayOf.values) }

  /// The relays to ask for each author, grouped by relay, in relay order.
  public static func assign(
    _ authors: [PublicKey], plan: OutboxPlan?, ownReadRelays: [RelayURL], open: Set<RelayURL>
  ) -> [(relay: RelayURL, authors: [PublicKey])] {
    let own = RouteDiscovery.unique(ownReadRelays).filter { open.contains($0) && !BootstrapRelays.isIndex($0) }
    // The own relays hold different people, and nobody else is asked: what only one of them has would never show.
    let limit = plan?.mode == .ownRelays ? QueryPlanner.ownRelayLimit : relaysPerAuthor
    var byRelay: [RelayURL: Set<PublicKey>] = [:]
    for author in authors {
      let routed = (plan?.relaysByAuthor[author] ?? []).filter { open.contains($0) && !BootstrapRelays.isIndex($0) }
      for relay in (routed.isEmpty ? own : routed).prefix(limit) {
        byRelay[relay, default: []].insert(author)
      }
    }
    return byRelay.keys.sorted().map { ($0, byRelay[$0, default: []].sorted()) }
  }

  /// Starts a lookup over an assignment: its number and one fetch per relay.
  public mutating func start(_ assignment: [(relay: RelayURL, authors: [PublicKey])]) -> (
    lookup: Int, requests: [(relay: RelayURL, spec: RequestSpec)]
  ) {
    nextLookup += 1
    var requests: [(relay: RelayURL, spec: RequestSpec)] = []
    for (relay, authors) in assignment where !authors.isEmpty {
      nextRequest += 1
      let id = RequestID("\(prefix)\(nextRequest)")
      lookupOf[id] = nextLookup
      relayOf[id] = relay
      authorsOf[id] = authors
      let filter = Filter(authors: authors, kinds: [kind], limit: authors.count)
      requests.append((relay, RequestSpec(id: id, mode: .fetch, filters: [filter])))
    }
    if !requests.isEmpty { running[nextLookup] = Set(requests.map(\.spec.id)) }
    return (nextLookup, requests)
  }

  /// A request ended (an answer, a refusal, a timeout, or the relay could not take it): the lookup it belongs to, when
  /// that ended with it. `answered`: with EOSE, so the relay said all it has of its authors (`takeAnswered(_:)`).
  public mutating func finished(_ id: RequestID, answered: Bool = false) -> Int? {
    relayOf[id] = nil
    let authors = authorsOf.removeValue(forKey: id) ?? []
    guard let lookup = lookupOf.removeValue(forKey: id), var requests = running[lookup] else { return nil }
    if answered { self.answered[lookup, default: []].formUnion(authors) }
    requests.remove(id)
    guard requests.isEmpty else {
      running[lookup] = requests
      return nil
    }
    running[lookup] = nil
    return lookup
  }

  /// The authors at least one relay answered about in a lookup that ended.
  public mutating func takeAnswered(_ lookup: Int) -> Set<PublicKey> { answered.removeValue(forKey: lookup) ?? [] }

  public func isRunning(_ lookup: Int) -> Bool { running[lookup] != nil }

  /// The lookup reached its deadline: it ends, and returns its requests still running, to cancel (by id order).
  public mutating func expire(_ lookup: Int) -> [(relay: RelayURL, id: RequestID)] {
    guard let requests = running.removeValue(forKey: lookup) else { return [] }
    return requests.sorted { $0.raw < $1.raw }.compactMap { id in
      lookupOf[id] = nil
      authorsOf[id] = nil
      return relayOf.removeValue(forKey: id).map { ($0, id) }
    }
  }
}
