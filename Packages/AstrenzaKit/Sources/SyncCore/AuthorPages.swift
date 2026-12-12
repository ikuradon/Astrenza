import AstrenzaCore
import NostrKit
import RelayCore

/// The pages of one author's posts that a profile asks for (decision 0002, "Profiles"): which relays are asked, what,
/// when a page ended and how far down the profile list may show. Pure (R1); the sync shell opens the sessions, submits
/// the requests and feeds back what they brought and how they ended. What the relays send is verified and written to
/// the store like any event, and nothing here is written to coverage.
///
/// - A page asks each relay for the author's notes, deletions and reposts older than `until` (inclusive; the newest
///   page has none), `limit` of them, or the relay's `max_limit` when that is lower (the pool would lower it so); the
///   newest page also asks for the author's kind 0, 3 and 10002.
/// - Its relays: the write relays of the author's stored kind 10002, else of the stored kind 3 relay map, else the
///   relays the home plan reads the author from, else the account's own read relays; never an index relay; at most
///   `relayLimit` (fewer in mobile data mode), relays with an open session first. A round ends when every request of it
///   ended, however it ended, or `grace` after its first relay answered, or at `deadline` when none answered in time
///   (its requests still running are cancelled). The shell may run one follow-up round on relays the first round's
///   kind 10002 named (`followUp`).
/// - A page ends for display when its rounds ended (`end`). Requests a grace cut short keep running to their own
///   deadline (`deadline` after their round began to wait), and are cancelled only then: what they bring is stored and
///   reaches the lists as late inserts, and the page's final result (`endRest`) counts them.
/// - What it claims (`Result.lowerBound`): among the requests that filled the limit they asked, the newest of the oldest
///   event each sent, so a relay that sent fewer is never skipped by another relay's older post; no bound when none
///   filled it. How far the relays reached (`Result.reached`) counts every request that sent something older than
///   `until`: a relay may cut its answer below the limit without saying so.
public struct AuthorPages: Hashable, Sendable {
  public static let requestPrefix = "author-"
  public static let deadline: Interval = .seconds(10)
  /// How long a round waits for its other relays once one answered. Not the whole deadline: the profile shows no post
  /// until its first page ended, and one relay of an author's list that is down or slow is common, so waiting for it
  /// would show an empty profile for the deadline, twice with a follow-up round. A relay cut short still runs to the
  /// deadline after the page ended for display.
  public static let grace: Interval = .seconds(3)
  public static let postKinds = [1, 5, 6]
  public static let listKinds = [0, 3, 10_002]
  public static let pageLimit = 50
  public static let mobileDataPageLimit = 20
  public static let relayLimit = 3
  public static let mobileDataRelayLimit = 2

  public static func isAuthorPage(_ id: RequestID) -> Bool { id.raw.hasPrefix(requestPrefix) }

  /// Why a page brought nothing to judge.
  public enum Failure: Hashable, Sendable {
    /// No relay to ask: no route and no own read relay, or none whose session could open.
    case noRelay
    /// No relay answered (each closed, timed out, refused or went away before EOSE).
    case noAnswer
    /// The device had no network path: the page asked no relay, or it went away before any answered.
    case noConnection
  }

  /// How a page ended.
  public struct Result: Hashable, Sendable {
    /// The profile list may show the author's stored posts down to this time (inclusive); `nil`: no bound.
    public var lowerBound: Int64?
    /// Among the requests that sent events older than `until` (any for the newest page), filled or not, the newest of
    /// the oldest each sent; `nil` when none did. Fewer events than the limit prove nothing (a relay can cap its
    /// answers without saying so), so this claims nothing: the next page may start there when no request filled it.
    public var reached: Int64?
    /// Relays asked, in the order they were asked, and those that answered every filter with EOSE.
    public var asked: [RelayURL] = []
    public var answered: [RelayURL] = []
    /// Posts (kinds 1 and 6) the relays sent: each relay's copies of one event count once, and an event two relays
    /// sent counts once per relay.
    public var posts = 0
    /// No relay answered while the device had no network path.
    public var offline = false
    /// The page's number while requests a grace cut short still run (the shell gives its final result once they
    /// ended); `nil` when nothing runs after this result.
    public var rest: Int?

    public init(
      lowerBound: Int64? = nil, reached: Int64? = nil, asked: [RelayURL] = [], answered: [RelayURL] = [],
      posts: Int = 0, offline: Bool = false
    ) {
      self.lowerBound = lowerBound
      self.reached = reached
      self.asked = asked
      self.answered = answered
      self.posts = posts
      self.offline = offline
    }

    public var failure: Failure? {
      if offline, answered.isEmpty { return .noConnection }
      if asked.isEmpty { return .noRelay }
      return answered.isEmpty ? .noAnswer : nil
    }
  }

  /// One page being fetched.
  public struct Fetch: Hashable, Sendable {
    public let author: PublicKey
    public let until: Int64?
    public let limit: Int
    /// Relays asked so far, over every round.
    public fileprivate(set) var asked: [RelayURL] = []
    public fileprivate(set) var rounds = 0
    /// The requests of the round running now, and those a grace cut short that run on to their deadline.
    fileprivate var running: Set<RequestID> = []
    fileprivate var late: Set<RequestID> = []
    /// The page ended for display (`end`) and waits for its late requests.
    fileprivate var shown = false
    fileprivate var requests: [RequestID] = []
    /// When the round running began to wait for its relays, and when its first relay answered.
    fileprivate var waitingSince: Instant?
    fileprivate var firstAnswer: Instant?

    /// The newest page: it also asks for the author's lists.
    public var isNewest: Bool { until == nil }
  }

  private struct Request: Hashable, Sendable {
    let relay: RelayURL
    let fetch: Int
    let round: Int
    /// The limit it asked: the page's, or the relay's lower `max_limit`. A relay that sent this many filled the page.
    let limit: Int
    /// When it is cancelled at the latest: `deadline` after its round began to wait.
    var deadline: Instant?
    /// The distinct events counted: a relay that sends one event again (the pool reports every copy) fills no page.
    var seen: Set<EventID> = []
    var posts = 0
    var oldest: Int64?
    var answered = false
  }

  public private(set) var fetches: [Int: Fetch] = [:]
  private var requests: [RequestID: Request] = [:]
  private var nextFetch = 0
  private var nextRequest = 0

  public init() {}

  // MARK: Relays

  /// The relays a page of `author` is asked on, at most `limit`: route steps 1 and 2 over the author's stored lists
  /// (`lists`: kind 10002 and kind 3 events, any authors), else the first of `fallbacks` that names a relay (the shell
  /// passes the home plan's relays for the author, then the account's own read relays); never an index relay; those in
  /// `open` first, each group in its list's order.
  public static func relays(
    for author: PublicKey, lists: [Event], fallbacks: [[RelayURL]], open: Set<RelayURL>, limit: Int
  ) -> [RelayURL] {
    let candidates = ([writeRelays(of: author, lists: lists)] + fallbacks)
      .map { RouteDiscovery.unique($0.filter { !BootstrapRelays.isIndex($0) }) }
    let chosen = candidates.first { !$0.isEmpty } ?? []
    return Array((chosen.filter { open.contains($0) } + chosen.filter { !open.contains($0) }).prefix(max(0, limit)))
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

  // MARK: Rounds

  /// Starts a page of `author` older than `until` (the newest page when `nil`) on `relays`: its number and one fetch
  /// per relay. `maxLimits`: the `max_limit` each relay's session plans with (the pool lowers a larger `limit` to it).
  /// A page with no relay is not kept; its number ends at once with `Failure.noRelay`.
  public mutating func start(
    author: PublicKey, until: Int64?, limit: Int, relays: [RelayURL], maxLimits: [RelayURL: Int] = [:]
  ) -> (fetch: Int, requests: [(relay: RelayURL, spec: RequestSpec)]) {
    nextFetch += 1
    let number = nextFetch
    guard !relays.isEmpty else { return (number, []) }
    fetches[number] = Fetch(author: author, until: until, limit: max(1, limit))
    return (number, round(number, on: relays, maxLimits: maxLimits))
  }

  /// A follow-up round of a running page on relays not asked yet (the shell passes the relays the newest page's kind
  /// 10002 named, within the relay limit): one fetch per new relay. None when the page is unknown or a round runs.
  public mutating func followUp(
    _ fetch: Int, relays: [RelayURL], maxLimits: [RelayURL: Int] = [:]
  ) -> [(relay: RelayURL, spec: RequestSpec)] {
    guard let page = fetches[fetch], page.running.isEmpty else { return [] }
    let new = RouteDiscovery.unique(relays.filter { !page.asked.contains($0) && !BootstrapRelays.isIndex($0) })
    return new.isEmpty ? [] : round(fetch, on: new, maxLimits: maxLimits)
  }

  private mutating func round(
    _ fetch: Int, on relays: [RelayURL], maxLimits: [RelayURL: Int]
  ) -> [(relay: RelayURL, spec: RequestSpec)] {
    guard var page = fetches[fetch] else { return [] }
    page.rounds += 1
    (page.waitingSince, page.firstAnswer) = (nil, nil)
    var started: [(relay: RelayURL, spec: RequestSpec)] = []
    for relay in relays {
      nextRequest += 1
      let id = RequestID("\(Self.requestPrefix)\(nextRequest)")
      let limit = min(page.limit, maxLimits[relay].map { max(1, $0) } ?? page.limit)
      var filters = [Filter(authors: [page.author], kinds: Self.postKinds, until: page.until, limit: limit)]
      if page.isNewest { filters.append(Filter(authors: [page.author], kinds: Self.listKinds, limit: 3)) }
      requests[id] = Request(relay: relay, fetch: fetch, round: page.rounds, limit: limit)
      page.running.insert(id)
      page.requests.append(id)
      page.asked.append(relay)
      started.append((relay, RequestSpec(id: id, mode: .fetch, filters: filters)))
    }
    fetches[fetch] = page
    return started
  }

  /// Events a request brought (verified; the store has them).
  public mutating func received(_ id: RequestID, _ events: [Event]) {
    guard var request = requests[id], let page = fetches[request.fetch] else { return }
    let until = page.until ?? .max
    for event in events where event.pubkey == page.author && Self.postKinds.contains(event.kind) {
      guard event.createdAt <= until, request.seen.insert(event.id).inserted else { continue }
      if event.kind != 5 { request.posts += 1 }
      request.oldest = min(request.oldest ?? event.createdAt, event.createdAt)
    }
    requests[id] = request
  }

  /// A request ended (`answered`: EOSE on every filter): the page whose round ended with it. A late request's end
  /// ends no round (`restEnded` says when the page's last one ended).
  public mutating func finished(_ id: RequestID, answered: Bool) -> Int? {
    guard var request = requests[id], var page = fetches[request.fetch],
      page.running.contains(id) || page.late.contains(id)
    else { return nil }
    request.answered = answered
    requests[id] = request
    if page.late.remove(id) != nil {
      fetches[request.fetch] = page
      return nil
    }
    page.running.remove(id)
    fetches[request.fetch] = page
    return page.running.isEmpty ? request.fetch : nil
  }

  /// The round running of `fetch` waits for its relays from `now` (the shell submitted its requests): when it ends at
  /// the latest, `deadline` later or `grace` after its first answer if that is sooner. `nil` when no round runs.
  public mutating func waits(_ fetch: Int, from now: Instant) -> Instant? {
    guard var page = fetches[fetch], !page.running.isEmpty else { return nil }
    page.waitingSince = now
    fetches[fetch] = page
    for id in page.running { requests[id]?.deadline = now + Self.deadline }
    return roundEnd(page)
  }

  /// A request of a round still running answered at `now`: when it is the round's first answer and the round waits,
  /// its new end (`grace` later, never past its deadline). `nil` when the end did not change.
  public mutating func answered(_ id: RequestID, at now: Instant) -> (fetch: Int, end: Instant)? {
    guard let request = requests[id], request.answered, var page = fetches[request.fetch], !page.running.isEmpty,
      request.round == page.rounds, page.firstAnswer == nil
    else { return nil }
    page.firstAnswer = now
    fetches[request.fetch] = page
    return roundEnd(page).map { (request.fetch, $0) }
  }

  private func roundEnd(_ page: Fetch) -> Instant? {
    guard let since = page.waitingSince else { return nil }
    let deadline = since + Self.deadline
    return page.firstAnswer.map { min(deadline, max(since, $0) + Self.grace) } ?? deadline
  }

  /// The round running reached its end at `now`: it ends. Its requests still running whose deadline came (all, at the
  /// deadline) are returned, to cancel (by id order); the others, cut by the grace, run on as late requests.
  public mutating func expire(_ fetch: Int, at now: Instant) -> [(relay: RelayURL, id: RequestID)] {
    guard var page = fetches[fetch] else { return [] }
    let running = page.running.sorted { $0.raw < $1.raw }
    page.running = []
    let due = running.filter { id in requests[id]?.deadline.map { $0 <= now } ?? true }
    page.late.formUnion(Set(running).subtracting(due))
    fetches[fetch] = page
    return due.compactMap { id in requests[id].map { ($0.relay, id) } }
  }

  /// When the page's next late request reaches its deadline; `nil` when none runs.
  public func lateDeadline(_ fetch: Int) -> Instant? {
    fetches[fetch]?.late.compactMap { requests[$0]?.deadline }.min()
  }

  /// The late requests whose deadline came by `now` (all when `nil`: the network path went away) end: they are
  /// returned, to cancel (by id order).
  public mutating func expireLate(_ fetch: Int, at now: Instant?) -> [(relay: RelayURL, id: RequestID)] {
    guard var page = fetches[fetch] else { return [] }
    let due = page.late.filter { id in
      guard let now, let deadline = requests[id]?.deadline else { return true }
      return deadline <= now
    }
    page.late.subtract(due)
    fetches[fetch] = page
    return due.sorted { $0.raw < $1.raw }.compactMap { id in requests[id].map { ($0.relay, id) } }
  }

  public func isRunning(_ fetch: Int) -> Bool { fetches[fetch].map { !$0.running.isEmpty } ?? false }

  /// Whether the page has late requests running.
  public func hasLate(_ fetch: Int) -> Bool { fetches[fetch].map { !$0.late.isEmpty } ?? false }

  /// Ends the page for display: how far down it reached, and which relays answered, so far. It stays while late
  /// requests run (`Result.rest`), and `endRest` gives its final result. `nil` for a page not running.
  public mutating func end(_ fetch: Int) -> Result? {
    guard var page = fetches[fetch], !page.shown else { return nil }
    var result = result(of: page)
    if page.late.isEmpty {
      finish(fetch)
    } else {
      page.shown = true
      fetches[fetch] = page
      result.rest = fetch
    }
    return result
  }

  /// The final result of a page that ended for display once its late requests ended: what every request of it
  /// brought, the late ones included. `nil` while one runs, and for a page not shown.
  public mutating func endRest(_ fetch: Int) -> Result? {
    guard let page = fetches[fetch], page.shown, page.late.isEmpty else { return nil }
    let result = result(of: page)
    finish(fetch)
    return result
  }

  private func result(of page: Fetch) -> Result {
    var result = Result(asked: page.asked)
    for id in page.requests {
      guard let request = requests[id] else { continue }
      if request.answered { result.answered.append(request.relay) }
      result.posts += request.posts
      guard let oldest = request.oldest else { continue }
      if request.seen.count >= request.limit { result.lowerBound = max(result.lowerBound ?? oldest, oldest) }
      if oldest < page.until ?? .max { result.reached = max(result.reached ?? oldest, oldest) }
    }
    return result
  }

  private mutating func finish(_ fetch: Int) {
    guard let page = fetches.removeValue(forKey: fetch) else { return }
    for id in page.requests { requests[id] = nil }
  }

  /// The page a request belongs to.
  public func fetch(of id: RequestID) -> Int? { requests[id]?.fetch }

  /// The requests running on `relay`, late ones included (by id order).
  public func requests(on relay: RelayURL) -> [RequestID] {
    requests.filter { id, request in
      request.relay == relay
        && (fetches[request.fetch].map { $0.running.contains(id) || $0.late.contains(id) } ?? false)
    }.keys.sorted { $0.raw < $1.raw }
  }
}
