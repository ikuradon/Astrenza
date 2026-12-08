import AstrenzaCore
import NostrKit
import RelayCore
import StoreCore

/// What discovery found for a read-only account.
public struct DiscoveryResult: Hashable, Sendable {
  public let account: PublicKey
  /// From the account's newest kind 3 (empty without one).
  public var follows: [PublicKey] = []
  /// The account's kind 10002 read relays (marked `read` or unmarked), usable ones only.
  public var ownReadRelays: [RelayURL] = []
  /// One route per followed author, with its source.
  public var routes: [PublicKey: AuthorRoute] = [:]
  /// The account's newest kind 0, for the entry screen.
  public var profile: Event?

  public init(account: PublicKey) {
    self.account = account
  }
}

/// The short-lived discovery plan of a read-only account (decision 0002, R10; it does not count toward the outbox
/// budget): one-shot fetches on the bootstrap relays, in phases.
///
/// 1. The account's kinds 0, 3 and 10002 on every bootstrap relay.
/// 2. The followees' kind 10002 through purplepag.es and the bootstrap relays.
/// 3. For followees without usable kind 10002 write relays, their kind 3 (the legacy relay map) on the same relays.
/// 4. For followees still without a route, their kind 0 (the shell reads the NIP-05 address there), then
///    `lookupNIP05`: the shell answers each with `nip05` (the verified document's relays, or nil), until the deadline.
///
/// A phase ends when all its fetches ended, however they ended; an unreachable relay ends its fetches as interrupted.
/// Then `RouteDiscovery` gives the routes, with the bootstrap relays (without the index) as the last step.
public struct DiscoveryMachine: Hashable, Sendable {
  public enum Phase: Hashable, Sendable {
    case idle
    case account
    case relayLists
    case contactLists
    case profiles
    case nip05
    case done
  }

  public enum Input: Hashable, Sendable {
    case start
    /// Events a fetch received (verified and stored by the shell).
    case events(RequestID, [Event])
    case finished(RequestID)
    /// The relays of the author's verified NIP-05 document, or nil when the lookup failed or did not verify.
    case nip05(PublicKey, relays: [String]?)
    /// The NIP-05 deadline passed.
    case timer
  }

  public enum Command: Hashable, Sendable {
    case submit(RelayURL, RequestSpec)
    case lookupNIP05([PublicKey])
    case scheduleTimer(at: Instant)
    case cancelTimer
    case finished(DiscoveryResult)
  }

  public let account: PublicKey
  /// The relays discovery holds sockets on (for the socket cap of the outbox plan).
  public let relays: [RelayURL]
  public let nip05Timeout: Interval
  /// Authors per filter.
  public let chunkSize: Int
  public private(set) var phase = Phase.idle
  private var pending: Set<RequestID> = []
  private var relayLists: [PublicKey: Event] = [:]
  private var contactLists: [PublicKey: Event] = [:]
  private var profiles: [PublicKey: Event] = [:]
  private var nip05Relays: [PublicKey: [String]] = [:]
  private var awaitingNIP05: Set<PublicKey> = []
  private var follows: [PublicKey] = []
  private var requestNumber = 0

  public init(
    account: PublicKey, bootstrap: [RelayURL] = BootstrapRelays.defaults, nip05Timeout: Interval = .seconds(10),
    chunkSize: Int = 100
  ) {
    self.account = account
    relays = RouteDiscovery.unique(bootstrap)
    self.nip05Timeout = nip05Timeout
    self.chunkSize = max(1, chunkSize)
  }

  public mutating func handle(_ input: Input, now: Instant) -> [Command] {
    switch input {
    case .start:
      guard phase == .idle else { return [] }
      phase = .account
      return fetch(authors: [account], kinds: [0, 3, RelayLists.relayListKind])
    case .events(let id, let events):
      if pending.contains(id) { keep(events) }
      return []
    case .finished(let id):
      guard pending.remove(id) != nil, pending.isEmpty else { return [] }
      return advance(now: now)
    case .nip05(let author, let relays): return answered(author, relays: relays)
    case .timer: return phase == .nip05 ? finish() : []
    }
  }

  private mutating func answered(_ author: PublicKey, relays: [String]?) -> [Command] {
    guard phase == .nip05, awaitingNIP05.remove(author) != nil else { return [] }
    if let relays { nip05Relays[author] = relays }
    return awaitingNIP05.isEmpty ? [.cancelTimer] + finish() : []
  }

  /// The next phase, once every fetch of this one ended.
  private mutating func advance(now: Instant) -> [Command] {
    switch phase {
    case .account:
      follows = contactLists[account].map(RelayLists.follows(contactList:)) ?? []
      phase = .relayLists
      return fetchOrAdvance(follows, kind: RelayLists.relayListKind, now: now)
    case .relayLists:
      phase = .contactLists
      return fetchOrAdvance(withoutRoute(through: [.relayList]), kind: RelayLists.contactListKind, now: now)
    case .contactLists:
      phase = .profiles
      return fetchOrAdvance(withoutRoute(through: [.relayList, .contactList]), kind: 0, now: now)
    case .profiles:
      let authors = withoutRoute(through: [.relayList, .contactList])
      guard !authors.isEmpty else { return finish() }
      phase = .nip05
      awaitingNIP05 = Set(authors)
      return [.lookupNIP05(authors), .scheduleTimer(at: now + nip05Timeout)]
    default: return []
    }
  }

  private mutating func fetchOrAdvance(_ authors: [PublicKey], kind: Int, now: Instant) -> [Command] {
    let commands = fetch(authors: authors, kinds: [kind])
    return commands.isEmpty ? advance(now: now) : commands
  }

  /// One fetch per relay and chunk of authors, one filter per kind (limit: one event per author and kind).
  private mutating func fetch(authors: [PublicKey], kinds: [Int]) -> [Command] {
    let sorted = authors.sorted()
    var commands: [Command] = []
    for relay in relays {
      for start in stride(from: 0, to: sorted.count, by: chunkSize) {
        let chunk = Array(sorted[start..<min(sorted.count, start + chunkSize)])
        requestNumber += 1
        let id = RequestID("discovery-\(requestNumber)")
        pending.insert(id)
        let filters = kinds.map { Filter(authors: chunk, kinds: [$0], limit: chunk.count) }
        commands.append(.submit(relay, RequestSpec(id: id, mode: .fetch, filters: filters)))
      }
    }
    return commands
  }

  /// Keeps the newest kind 0, 3 and 10002 per author.
  private mutating func keep(_ events: [Event]) {
    for event in events {
      switch event.kind {
      case 0: Self.keepNewest(event, in: &profiles)
      case RelayLists.contactListKind: Self.keepNewest(event, in: &contactLists)
      case RelayLists.relayListKind: Self.keepNewest(event, in: &relayLists)
      default: continue
      }
    }
  }

  private static func keepNewest(_ event: Event, in table: inout [PublicKey: Event]) {
    if let stored = table[event.pubkey], !ReplaceableKey.replaces(event, stored) { return }
    table[event.pubkey] = event
  }

  private var inputs: RouteInputs {
    RouteInputs(
      relayLists: Array(relayLists.values), contactLists: Array(contactLists.values), nip05Relays: nip05Relays,
      bootstrap: relays)
  }

  /// Follows whose route does not come from one of these sources.
  private func withoutRoute(through sources: Set<RouteSource>) -> [PublicKey] {
    let routes = RouteDiscovery.routes(for: follows, from: inputs)
    return follows.filter { !sources.contains(routes[$0]?.source ?? .bootstrap) }
  }

  private mutating func finish() -> [Command] {
    phase = .done
    awaitingNIP05 = []
    var result = DiscoveryResult(account: account)
    result.follows = follows
    result.routes = RouteDiscovery.routes(for: follows, from: inputs)
    result.ownReadRelays = RouteDiscovery.unique(
      (relayLists[account].map(RelayLists.entries(relayList:)) ?? []).filter(\.read).compactMap {
        RouteDiscovery.usableRelay($0.url)
      })
    result.profile = profiles[account]
    return [.finished(result)]
  }
}
