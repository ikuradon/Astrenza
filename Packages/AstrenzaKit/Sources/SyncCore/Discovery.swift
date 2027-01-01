import AstrenzaCore
import NostrKit
import RelayCore
import StoreCore

/// The short-lived discovery plan of a read-only account (decision 0002, R10; it does not count toward the outbox
/// budget): one-shot fetches on the bootstrap relays, in phases.
///
/// 1. The account's kinds 0, 3 and 10002 on every bootstrap relay, and on `accountRelays`, which may be the only ones
///    with the newest versions.
/// 2. The followees' kind 10002.
/// 3. For followees without usable kind 10002 write relays, their kind 3 (the legacy relay map).
/// 4. For followees still without a route, their kind 0 (the shell reads the NIP-05 address there), then
///    `lookupNIP05`: the shell answers each with `nip05` (the verified document's relays, or nil), until the deadline.
///
/// Phases 2-4 ask in steps (owner decision 2026-12-08): purplepag.es first, then directory.yabu.me for the authors the
/// first index did not answer for (no event of the kind), then the other bootstrap relays for those still missing. An
/// index missing from the configured list is skipped; a step with no missing author ends the phase.
///
/// Cheap refetch (owner decision 2026-12-08): the stored kind 0, 3 and 10002 versions are an input (`known`). An author
/// whose version of a kind is known is asked for that kind with `since` = its `created_at` + 1, and an empty answer
/// means "unchanged": the known version stays and counts as found, so later steps do not ask for it again. Only an
/// answer counts: a fetch that `failed` (the relay was down, the request was refused or interrupted) leaves its
/// authors missing, so the next step asks for them. A newer answer replaces the known version; an older or equal one (a
/// relay that ignores `since`) does not.
///
/// A step ends when all its fetches ended, however they ended; an unreachable relay ends its fetches as interrupted.
/// Then `RouteDiscovery` gives the routes, with the bootstrap relays (without the index relays) as the last step.
///
/// "My relays only" stops after the first phase: everybody is read from the
/// account's own read relays, so nobody's route is needed, and the account's lists are asked for there as well. Only an
/// account whose relays are not known yet is looked up on the bootstrap relays, and for its relay list alone.
///
/// Of a list of people (`list`), the first phase asks for that and its owner's kind 10002, on the bootstrap relays and
/// those its address names, then on the relays the owner writes to: lists are seldom anywhere else. The people it names
/// are then looked up as follows are.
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
    /// The fetch ended with an answer (EOSE on every filter).
    case finished(RequestID)
    /// The fetch ended without an answer (unreachable, interrupted, CLOSED or refused): its authors stay missing.
    case failed(RequestID)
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
  /// The configured bootstrap relays.
  public let relays: [RelayURL]
  public let nip05Timeout: Interval
  /// Authors per filter.
  public let chunkSize: Int
  /// Filters per request: the `since` groups of a refetch can make one filter per author, and a relay may refuse a REQ
  /// with more filters than it allows without advertising it (review r1 F7). The rest go out as further requests.
  public let maxFilters: Int
  /// Of a longer follow list only the last ones, the newest, are read; nil: all.
  public let followLimit: Int?
  public private(set) var phase = Phase.idle
  /// The relays of each step of phases 2-4: each index relay of the list alone, in `BootstrapRelays.indexes` order,
  /// then the other relays.
  public let steps: [[RelayURL]]
  private var step = 0
  private var stepKind = 0
  private var stepAuthors: [PublicKey] = []
  private var pending: Set<RequestID> = []
  /// The authors each fetch asks for.
  private var requestAuthors: [RequestID: [PublicKey]] = [:]
  private var share = DiscoveryShare()
  /// Authors with a known version, per kind (from `known`).
  private var knownAuthors: [Int: Set<PublicKey>] = [:]
  /// Authors an event of the kind arrived for from a relay, per kind.
  private var received: [Int: Set<PublicKey>] = [:]
  /// Authors of the current phase a fetch answered for (EOSE).
  private var answeredInPhase: Set<PublicKey> = []
  private(set) var relayLists: [PublicKey: Event] = [:]
  private var contactLists: [PublicKey: Event] = [:]
  private var profiles: [PublicKey: Event] = [:]
  private var nip05Relays: [PublicKey: [String]] = [:]
  private var awaitingNIP05: Set<PublicKey> = []
  private var follows: [PublicKey] = []
  /// "My relays only": the own read relays asked so far; nil in outbox mode.
  private(set) var ownAsked: Set<RelayURL>?
  /// "My relays only", for the Home of somebody else than the reader: the reader's read relays.
  private let listRelays: [RelayURL]?
  /// The list whose people are looked for in place of the account's follows, and its newest version.
  let list: EventCoordinate?
  private let listHints: [RelayURL]
  private let accountRelays: [RelayURL]
  private(set) var listEvent: Event?
  /// The relays asked for it so far.
  var listAsked: Set<RelayURL> = []
  /// Whether relays answered, and others did not, when they were asked for the account's own lists.
  private var (hasAnswer, hasSilence) = (false, false)
  /// The number of the last request this machine sent (`discovery-n`); a later machine starts after it
  /// (`requestBase`), so a late answer to an earlier discovery is never taken for one of its own.
  public private(set) var requestNumber = 0

  /// `known`: the stored kind 0, 3 and 10002 events (any authors; other kinds are ignored), for the cheap refetch.
  /// `requestBase`: the number of the last request an earlier discovery sent; this one numbers its requests after it.
  /// `mode`: with `ownRelays`, only the read relays of the account's own relay list are asked, by the known one first.
  /// `listRelays`: those to ask then in place of them, when `account` is not who reads; no other is asked.
  /// `list`: a list `account` owns, whose people are looked for, and `listHints` relays that may have it.
  /// `accountRelays`: those the account writes to or reads from, as far as they are known, to ask for its own lists too.
  public init(
    account: PublicKey, bootstrap: [RelayURL] = BootstrapRelays.defaults, nip05Timeout: Interval = .seconds(10),
    chunkSize: Int = 100, maxFilters: Int = 16, known: [Event] = [], requestBase: Int = 0,
    mode: ReadMode = .outbox, listRelays: [RelayURL]? = nil, followLimit: Int? = nil,
    list: EventCoordinate? = nil, listHints: [RelayURL] = [], accountRelays: [RelayURL] = []
  ) {
    self.account = account
    (self.list, self.listHints, self.accountRelays) = (list, listHints, accountRelays)
    ownAsked = mode == .ownRelays ? [] : nil
    self.listRelays = listRelays
    requestNumber = max(0, requestBase)
    relays = RouteDiscovery.unique(bootstrap)
    let relays = relays
    let others = relays.filter { !BootstrapRelays.isIndex($0) }
    let indexes = BootstrapRelays.indexes.compactMap { BootstrapRelays.spelling(of: $0, in: relays) }
    steps = indexes.map { [$0] } + (others.isEmpty ? [] : [others])
    self.nip05Timeout = nip05Timeout
    self.chunkSize = max(1, chunkSize)
    self.maxFilters = max(1, maxFilters)
    self.followLimit = followLimit
    keep(known)
    for event in known where [0, RelayLists.contactListKind, RelayLists.relayListKind].contains(event.kind) {
      knownAuthors[event.kind, default: []].insert(event.pubkey)
    }
  }

  public mutating func handle(_ input: Input, now: Instant) -> [Command] {
    defer { share.reach(phase, step: step, of: steps.count, isOwnRelays: ownAsked != nil) }
    switch input {
    case .start: return start()
    case .events(let id, let events):
      guard pending.contains(id) else { return [] }
      keep(events)
      for event in events { received[event.kind, default: []].insert(event.pubkey) }
      return []
    case .finished(let id):
      guard pending.contains(id) else { return [] }
      answeredInPhase.formUnion(requestAuthors[id] ?? [])
      hasAnswer = hasAnswer || phase == .account
      share.answered(id)
      return ended(id, now: now)
    case .failed(let id):
      hasSilence = hasSilence || phase == .account && pending.contains(id)
      return ended(id, now: now)
    case .nip05(let author, let relays): return answered(author, relays: relays)
    case .timer: return phase == .nip05 ? finish() : []
    }
  }

  private mutating func start() -> [Command] {
    guard phase == .idle else { return [] }
    phase = .account
    guard ownAsked != nil else {
      if list != nil { return fetchList(on: relays + listHints) }
      let asked = RouteDiscovery.unique(relays + accountRelays)
      return fetch(authors: [account], kinds: [0, 3, RelayLists.relayListKind], on: asked)
    }
    let elsewhere = listRelays == nil ? relays : []
    let commands = askOwnRelays() ?? fetch(authors: [account], kinds: [RelayLists.relayListKind], on: elsewhere)
    return commands.isEmpty ? finish() : commands
  }

  /// A fetch ended; once every fetch of the step ended, the next step or phase starts.
  private mutating func ended(_ id: RequestID, now: Instant) -> [Command] {
    guard pending.remove(id) != nil else { return [] }
    requestAuthors[id] = nil
    guard pending.isEmpty else { return [] }
    return nextStep() ?? advance(now: now)
  }

  private mutating func answered(_ author: PublicKey, relays: [String]?) -> [Command] {
    guard phase == .nip05, awaitingNIP05.remove(author) != nil else { return [] }
    if let relays { nip05Relays[author] = relays }
    share.answered()
    return awaitingNIP05.isEmpty ? [.cancelTimer] + finish() : []
  }

  /// The next phase, once every fetch of this one ended.
  private mutating func advance(now: Instant) -> [Command] {
    switch phase {
    case .account:
      if let commands = askOwnRelays() ?? askListOwnersRelays() { return commands }
      follows =
        list == nil
        ? contactLists[account].map(RelayLists.follows(contactList:)) ?? []
        : listEvent.flatMap(PeopleList.init(event:))?.people ?? []
      if let followLimit { follows = follows.suffix(followLimit) }
      guard ownAsked == nil else { return finish() }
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
      share.begin(authors.count)
      return [.lookupNIP05(authors), .scheduleTimer(at: now + nip05Timeout)]
    default: return []
    }
  }

  /// "My relays only": asks the own relays not asked yet for the account's lists; nil when there is none. A newer relay
  /// list found there may name others to read from, which are asked in their turn.
  private mutating func askOwnRelays() -> [Command]? {
    guard let asked = ownAsked else { return nil }
    let read = ownReadRelays
    // Without one to read from, the bootstrap relays are asked for the relay list.
    let next = (listRelays ?? (read.isEmpty ? [] : RouteDiscovery.unique(read + accountRelays)))
      .filter { !asked.contains($0) }
    guard !next.isEmpty else { return nil }
    // The relays asked before were only asked where these are.
    if asked.isEmpty { (hasAnswer, hasSilence) = (false, false) }
    ownAsked = asked.union(next)
    if list != nil { return fetchList(on: next) }
    return fetch(authors: [account], kinds: [0, 3, RelayLists.relayListKind], on: next)
  }

  private var ownReadRelays: [RelayURL] {
    ReadRule.readRelays(of: account, lists: [relayLists[account]].compactMap(\.self))
  }

  /// Starts the phase's first step, or the next phase when there is nothing to ask.
  private mutating func fetchOrAdvance(_ authors: [PublicKey], kind: Int, now: Instant) -> [Command] {
    step = 0
    stepKind = kind
    stepAuthors = authors
    answeredInPhase = []
    let commands = steps.isEmpty ? [] : fetch(authors: authors, kinds: [kind], on: steps[0])
    return commands.isEmpty ? advance(now: now) : commands
  }

  /// The phase's next step for the authors no relay has answered for yet, or nil when the phase is done.
  private mutating func nextStep() -> [Command]? {
    guard [.relayLists, .contactLists, .profiles].contains(phase) else { return nil }
    while step + 1 < steps.count {
      step += 1
      stepAuthors = stepAuthors.filter { !found($0, kind: stepKind) }
      let commands = fetch(authors: stepAuthors, kinds: [stepKind], on: steps[step])
      if !commands.isEmpty { return commands }
    }
    return nil
  }

  /// A version of the kind by the author is known or was received.
  /// An event of the kind by the author arrived, or its known version was answered for (an empty answer to `since`
  /// means unchanged).
  private func found(_ author: PublicKey, kind: Int) -> Bool {
    received[kind, default: []].contains(author)
      || (knownAuthors[kind, default: []].contains(author) && answeredInPhase.contains(author))
  }

  /// The second after a known version, saturating: a signed `created_at` can be any Int64, `Int64.max` included.
  static func after(_ createdAt: Int64) -> Int64 { createdAt == .max ? .max : createdAt + 1 }

  /// The newest version of the kind by the author, known or received.
  private func version(_ author: PublicKey, kind: Int) -> Event? {
    switch kind {
    case 0: profiles[author]
    case RelayLists.contactListKind: contactLists[author]
    case RelayLists.relayListKind: relayLists[author]
    default: nil
    }
  }

  /// Keeps the newest kind 0, 3 and 10002 per author, and of the list.
  private mutating func keep(_ events: [Event]) {
    for event in events {
      switch event.kind {
      case 0: Self.keepNewest(event, in: &profiles)
      case RelayLists.contactListKind: Self.keepNewest(event, in: &contactLists)
      case RelayLists.relayListKind: Self.keepNewest(event, in: &relayLists)
      default:
        guard let list, PeopleList(event: event)?.address == list,
          listEvent.map({ ReplaceableKey.replaces(event, $0) }) ?? true
        else { continue }
        listEvent = event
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
    result.isList = list != nil
    result.follows = follows
    // The account's own lists were asked of every bootstrap relay in the first phase; with none, the last step serves.
    result.routes = RouteDiscovery.routes(for: result.homeAuthors, from: inputs)
    result.ownReadRelays = ownReadRelays
    result.profile = profiles[account]
    // An answer that broke off after the follow list is one.
    if received[RelayLists.contactListKind]?.contains(account) != true {
      result.answers = !hasAnswer ? .none : hasSilence && contactLists[account] == nil ? .some : .enough
    }
    return [.finished(result)]
  }
}

// What is asked.
extension DiscoveryMachine {
  /// The relays asked for anything so far, those that answered anything, and how much of everything is there.
  public var answers: RelayAnswers { share.answers }

  /// Fetches per relay and chunk of authors, one filter per kind and `since` group (limit: one event per author and
  /// kind), at most `maxFilters` filters per fetch.
  private mutating func fetch(authors: [PublicKey], kinds: [Int], on relays: [RelayURL]) -> [Command] {
    let sorted = authors.sorted()
    var commands: [Command] = []
    for relay in relays {
      for start in stride(from: 0, to: sorted.count, by: chunkSize) {
        let chunk = Array(sorted[start..<min(sorted.count, start + chunkSize)])
        let all = filters(chunk, kinds: kinds)
        for first in stride(from: 0, to: all.count, by: maxFilters) {
          commands.append(submit(Array(all[first..<min(all.count, first + maxFilters)]), to: relay))
        }
      }
    }
    return commands
  }

  mutating func submit(_ filters: [Filter], to relay: RelayURL) -> Command {
    requestNumber += 1
    let id = RequestID("discovery-\(requestNumber)")
    if pending.isEmpty { share.begin() }
    pending.insert(id)
    requestAuthors[id] = OutboxPlanner.uniqueKeys(filters.flatMap { $0.authors ?? [] })
    share.ask(relay, id)
    return .submit(relay, RequestSpec(id: id, mode: .fetch, filters: filters))
  }

  /// One filter per kind and `since`: authors without a known version of the kind in one filter without `since`, those
  /// with one grouped by its `created_at` + 1 (limit: one event per author).
  func filters(_ authors: [PublicKey], kinds: [Int]) -> [Filter] {
    kinds.flatMap { kind in
      let bySince = Dictionary(grouping: authors) { version($0, kind: kind).map { Self.after($0.createdAt) } }
      return bySince.keys.sorted { ($0 ?? .min) < ($1 ?? .min) }.map { since in
        let group = bySince[since] ?? []
        return Filter(authors: group, kinds: [kind], since: since, limit: group.count)
      }
    }
  }
}
