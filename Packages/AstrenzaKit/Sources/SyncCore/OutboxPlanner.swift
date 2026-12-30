import NostrKit
import RelayCore

/// How the home timeline reads (decision 0002, R8/R9).
public enum ReadMode: Hashable, Sendable {
  /// Each followed author from the author's own relays (the outbox model).
  case outbox
  /// Everything only from the account's own kind 10002 read relays ("own relays", the owner's "10003 mode").
  case ownRelays
}

/// The relay budget (decision 0002, S1; plan 5.2). Every number is a setting.
public struct OutboxBudget: Hashable, Sendable {
  /// Outbox relays plus the account's own read relays.
  public var relays = 20
  /// The relay budget in mobile data mode (R7).
  public var mobileData = 8
  /// Relays a resume burst pages at once.
  public var resume = 4
  /// Relays each author is read from, where possible.
  public var redundancy = 2
  /// Sockets the pool may hold in all (plan 5.2): the plan's relays and any others the pool holds (discovery).
  public var socketCap = 24

  public init() {}

  public func relays(mobileData: Bool) -> Int { mobileData ? self.mobileData : relays }
}

/// Why a followed author has no relay in the plan. Such authors are listed in relay diagnostics, not shown as gaps
/// (decision 0002, "Gaps", R8/R9).
public enum UnroutedReason: Hashable, Sendable, CustomStringConvertible {
  /// The author has no route at all.
  case noRoute
  /// Every relay of the author's route cannot serve this account (AUTH without a signer, paid, dead).
  case cannotServe
  /// The author's usable relays were left out by the budget or the socket cap.
  case outsideBudget
  /// No relay reads the author and a relay of its route (in own-relays mode, an own read relay) is degraded for now
  /// (repeated connection failures), whatever else left its other relays out. Temporary: the author keeps its gaps
  /// (decision 0002, "Gaps") and is planned again when the cooldown ends.
  case unreachable

  public var description: String {
    switch self {
    case .noRoute: "no route"
    case .cannotServe: "cannot serve"
    case .outsideBudget: "outside the budget"
    case .unreachable: "unreachable for now"
    }
  }
}

/// What the planner is asked to cover.
public struct OutboxRequest: Hashable, Sendable {
  public var follows: [PublicKey]
  public var routes: [PublicKey: AuthorRoute]
  /// The account, whose own posts are read like a follow's when `routes` names it, and always in own-relays mode. One
  /// that follows itself is a follow.
  public var account: PublicKey?
  /// The account's own kind 10002 read relays (marked `read` or unmarked). They count toward the budget; in outbox mode
  /// at most half of it is theirs.
  public var ownReadRelays: [RelayURL]
  /// Relays known not to serve this account (`routeCannotServe`, paid, dead for a long period).
  public var cannotServe: Set<RelayURL>
  /// Relays degraded for now (repeated connection failures, owner decision 2026-12-08): neither outbox candidates nor
  /// own read relays until their cooldown ends.
  public var unavailable: Set<RelayURL>
  public var budget: Int
  public var redundancy: Int
  public var socketCap: Int
  /// Sockets the pool holds for something else at the same time (the discovery plan): they count against the socket
  /// cap, and choosing one of them costs no new socket.
  public var reservedSockets: Set<RelayURL>
  public var mode: ReadMode
  /// Relays whose connection is open now: among candidates with the same coverage gain they come first (stickiness, so
  /// a replan keeps the sockets it has). Never above a higher gain.
  public var open: Set<RelayURL>

  public init(
    follows: [PublicKey], routes: [PublicKey: AuthorRoute], ownReadRelays: [RelayURL] = [],
    cannotServe: Set<RelayURL> = [], budget: Int, redundancy: Int = 2, socketCap: Int = 24,
    reservedSockets: Set<RelayURL> = [], mode: ReadMode = .outbox, open: Set<RelayURL> = [],
    unavailable: Set<RelayURL> = [], account: PublicKey? = nil
  ) {
    self.follows = follows
    self.routes = routes
    self.ownReadRelays = ownReadRelays
    self.cannotServe = cannotServe
    self.budget = budget
    self.redundancy = redundancy
    self.socketCap = socketCap
    self.reservedSockets = reservedSockets
    self.mode = mode
    self.open = open
    self.unavailable = unavailable
    self.account = account
  }

  public init(
    follows: [PublicKey], routes: [PublicKey: AuthorRoute], ownReadRelays: [RelayURL] = [],
    cannotServe: Set<RelayURL> = [], budget: OutboxBudget, mobileData: Bool = false,
    reservedSockets: Set<RelayURL> = [], mode: ReadMode = .outbox, open: Set<RelayURL> = [],
    unavailable: Set<RelayURL> = [], account: PublicKey? = nil
  ) {
    self.init(
      follows: follows, routes: routes, ownReadRelays: ownReadRelays, cannotServe: cannotServe,
      budget: budget.relays(mobileData: mobileData), redundancy: budget.redundancy, socketCap: budget.socketCap,
      reservedSockets: reservedSockets, mode: mode, open: open, unavailable: unavailable, account: account)
  }
}

extension OutboxRequest {
  /// The relay may be chosen: it can serve the account and is not degraded.
  func isCandidate(_ relay: RelayURL) -> Bool { !cannotServe.contains(relay) && !unavailable.contains(relay) }
}

/// Which relays the home timeline reads and which authors each one is asked for.
public struct OutboxPlan: Hashable, Sendable {
  /// The chosen relays, in the order they were chosen.
  public var relays: [RelayURL] = []
  /// The authors each chosen relay is asked for, sorted. A relay chosen for no author (an own read relay no author
  /// routes through) has an empty list.
  public var authorsByRelay: [RelayURL: [PublicKey]] = [:]
  /// The chosen relays each author is read from, in choice order (at most the redundancy in outbox mode, but for those
  /// without a relay list).
  public var relaysByAuthor: [PublicKey: [RelayURL]] = [:]
  /// Followed authors without a relay in the plan, with the reason.
  public var unrouted: [PublicKey: UnroutedReason] = [:]
  /// Followed authors (each once).
  public var follows: [PublicKey] = []
  /// The account, when it is read beside its follows: it has its relays in `relaysByAuthor` and `authorsByRelay`, and is
  /// in none of the counts and lists of follows. So its missing time is loaded with everyone's but makes no gap.
  public var ownAuthor: PublicKey?
  public var mode: ReadMode = .outbox

  public init() {}

  /// Followed authors read from at least one relay of their route.
  public var covered: Int { follows.count - unrouted.count }

  /// The share of follows covered (decision 0002, S1: shown in relay diagnostics); 1 with no follows.
  public var coveredShare: Double { follows.isEmpty ? 1 : Double(covered) / Double(follows.count) }
}

/// The relay selection step of plan 5.2 (decision 0002, S1): a greedy set cover under the budget, each author read
/// from `redundancy` relays where possible. Deterministic: the same request gives the same plan, whatever the order of
/// follows or route relays. Every tie on coverage goes to a relay that is open now (`open`), then to the lower URL.
///
/// - The account's own read relays come first and count toward the budget, but take at most half of it
///   (`ownRelayShare`, floor(budget / 2): 4 of 8, 10 of 20): the ones that cover the most follows first; on a tie an
///   open one first, then the lower URL (owner decision 2026-12-08, variant A, measured in S1). Own relays beyond that
///   share are left out.
/// - Then one relay the account writes to, when none of them is chosen and two slots are left (the last one is for the
///   follows): alone on it, the account would lose every comparison below, and its posts from another client would never
///   arrive.
/// - Then, while the budget and the socket cap allow, the relay that brings the most authors their first relay is
///   chosen, then the one that brings the most authors any relay they still need, then one that is open now, then the
///   lower URL.
/// - Each author is read from its first `redundancy` chosen route relays, in choice order. One without any relay list
///   is read from every chosen bootstrap relay instead: which of them it writes to is not known, and two of them can
///   lack most of its posts. It counts in the choice like the others, so no relay is chosen for that.
/// - Own-relays mode reads every follow from every own read relay and from no other, whatever its route (R8/R9).
///
/// Scoring uses routes only: `event_seen` is a hint, not proof that a relay holds an author's events (decision 0002,
/// M2b-4 review), so it never feeds this step.
public enum OutboxPlanner {
  public static func plan(_ request: OutboxRequest) -> OutboxPlan {
    var plan = OutboxPlan()
    plan.mode = request.mode
    plan.follows = uniqueKeys(request.follows)
    let own = request.account.flatMap { account in
      let isRead = request.mode == .ownRelays || request.routes[account] != nil
      return isRead && !plan.follows.contains(account) ? account : nil
    }
    let authors = plan.follows + [own].compactMap(\.self)
    var chooser = Chooser(request: request)
    switch request.mode {
    case .outbox:
      for relay in ownRelaysForOutbox(request, follows: plan.follows) { _ = chooser.choose(relay) }
      let written = Set((own.flatMap { request.routes[$0]?.relays } ?? []).filter(request.isCandidate))
      if chooser.room > 1, !written.contains(where: chooser.contains),
        let relay = ranked(written, request, follows: plan.follows).first
      {
        _ = chooser.choose(relay)
      }
      outbox(request, authors: authors, plan: &plan, chooser: &chooser)
    case .ownRelays:
      for relay in Set(request.ownReadRelays).sorted() where request.isCandidate(relay) {
        _ = chooser.choose(relay)
      }
      ownRelays(request, authors: authors, plan: &plan, chooser: chooser)
    }
    if let own {
      plan.ownAuthor = plan.relaysByAuthor[own] == nil ? nil : own
      // The reasons are the follows'.
      plan.unrouted[own] = nil
    }
    plan.relays = chooser.chosen
    for relay in plan.relays where plan.authorsByRelay[relay] == nil { plan.authorsByRelay[relay] = [] }
    for relay in plan.relays { plan.authorsByRelay[relay]?.sort() }
    return plan
  }

  /// The share of the budget the own read relays may take in outbox mode: floor(budget / 2).
  public static func ownRelayShare(budget: Int) -> Int { max(0, budget) / 2 }

  /// Variant A (S1): the usable own read relays by the number of follows whose usable route names them, most first,
  /// ties to an open relay and then by URL, at most `ownRelayShare` of them.
  static func ownRelaysForOutbox(_ request: OutboxRequest, follows: [PublicKey]) -> [RelayURL] {
    let own = Set(request.ownReadRelays).filter(request.isCandidate)
    return Array(ranked(own, request, follows: follows).prefix(ownRelayShare(budget: request.budget)))
  }

  /// `relays` by the number of follows whose usable route names them, most first, ties to an open relay and then by URL.
  private static func ranked(_ relays: Set<RelayURL>, _ request: OutboxRequest, follows: [PublicKey]) -> [RelayURL] {
    let usable = usableRelays(request)
    var cover: [RelayURL: Int] = [:]
    for author in follows {
      for relay in usable[author] ?? [] where relays.contains(relay) { cover[relay, default: 0] += 1 }
    }
    return relays.sorted { lhs, rhs in
      cover[lhs, default: 0] != cover[rhs, default: 0]
        ? cover[lhs, default: 0] > cover[rhs, default: 0] : before(lhs, rhs, open: request.open)
    }
  }

  /// The tie-break between relays of equal gain: an open relay first (stickiness), then the lower URL.
  static func before(_ lhs: RelayURL, _ rhs: RelayURL, open: Set<RelayURL>) -> Bool {
    let lhsOpen = open.contains(lhs)
    return lhsOpen != open.contains(rhs) ? lhsOpen : lhs < rhs
  }

  static func uniqueKeys(_ keys: [PublicKey]) -> [PublicKey] {
    var seen: Set<PublicKey> = []
    return keys.filter { seen.insert($0).inserted }
  }

  private static func outbox(
    _ request: OutboxRequest, authors: [PublicKey], plan: inout OutboxPlan, chooser: inout Chooser
  ) {
    let redundancy = max(1, request.redundancy)
    let usable = usableRelays(request)
    var need: [PublicKey: Int] = [:]
    for author in authors { need[author] = min(redundancy, usable[author]?.count ?? 0) }
    func assigned(_ author: PublicKey) -> Int { usable[author]?.filter(chooser.contains).count ?? 0 }
    while chooser.hasRoom {
      var gains: [RelayURL: (first: Int, any: Int)] = [:]
      for author in authors {
        let have = assigned(author)
        guard have < need[author, default: 0] else { continue }
        for relay in usable[author] ?? [] where !chooser.contains(relay) && chooser.canChoose(relay) {
          gains[relay, default: (0, 0)].any += 1
          if have == 0 { gains[relay, default: (0, 0)].first += 1 }
        }
      }
      let best = gains.min { lhs, rhs in
        (lhs.value.first, lhs.value.any) != (rhs.value.first, rhs.value.any)
          ? (lhs.value.first, lhs.value.any) > (rhs.value.first, rhs.value.any)
          : before(lhs.key, rhs.key, open: request.open)
      }
      guard let best else { break }
      _ = chooser.choose(best.key)
    }
    for author in authors {
      let relays = (usable[author] ?? []).filter(chooser.contains).sorted { chooser.rank($0) < chooser.rank($1) }
      let isGuess = request.routes[author]?.source == .bootstrap
      let picked = isGuess ? relays : Array(relays.prefix(redundancy))
      guard !picked.isEmpty else {
        plan.unrouted[author] = unroutedReason(author, request)
        continue
      }
      plan.relaysByAuthor[author] = picked
      for relay in picked { plan.authorsByRelay[relay, default: []].append(author) }
    }
  }

  /// Why an author has no chosen relay in outbox mode.
  private static func unroutedReason(_ author: PublicKey, _ request: OutboxRequest) -> UnroutedReason {
    guard request.routes[author]?.relays.isEmpty == false else { return .noRoute }
    return unusableReason(author, request) ?? .outsideBudget
  }

  /// Own-relays mode: everybody is asked for on every chosen own relay, wherever they write. Without a chosen one they
  /// all miss for the same reason; a relay that is only degraded is asked again soon, so they keep their gaps.
  private static func ownRelays(
    _ request: OutboxRequest, authors: [PublicKey], plan: inout OutboxPlan, chooser: Chooser
  ) {
    guard chooser.chosen.isEmpty else {
      for author in authors { plan.relaysByAuthor[author] = chooser.chosen }
      for relay in chooser.chosen { plan.authorsByRelay[relay] = authors }
      return
    }
    let own = Set(request.ownReadRelays).subtracting(request.cannotServe)
    let reason: UnroutedReason =
      if request.ownReadRelays.isEmpty {
        .noRoute
      } else if own.isEmpty {
        .cannotServe
      } else {
        own.contains(where: request.unavailable.contains) ? .unreachable : .outsideBudget
      }
    for author in authors { plan.unrouted[author] = reason }
  }

  /// Each author's route relays that can serve the account and are not degraded, each once.
  private static func usableRelays(_ request: OutboxRequest) -> [PublicKey: [RelayURL]] {
    request.routes.mapValues { route in RouteDiscovery.unique(route.relays.filter(request.isCandidate)) }
  }

  /// Why a routed author without a chosen relay has none, or nil when it was left out by the budget.
  /// A degraded relay of the route makes the author unreachable for now (it keeps its gaps), also when the budget left
  /// out its other relays (review r1 F4).
  private static func unusableReason(_ author: PublicKey, _ request: OutboxRequest) -> UnroutedReason? {
    let relays = request.routes[author]?.relays ?? []
    if relays.contains(where: { request.unavailable.contains($0) && !request.cannotServe.contains($0) }) {
      return .unreachable
    }
    return relays.contains(where: request.isCandidate) ? nil : .cannotServe
  }

  /// The resume order (decision 0002, S1: a smaller budget for resume bursts): first the relays a greedy cover with one
  /// relay per author picks among the plan's relays, at most `budget` of them, then the rest of the plan in plan order.
  /// A resume pages at most `budget` relays at once in this order, so the first wave reaches as many authors as it can.
  public static func burstOrder(_ plan: OutboxPlan, budget: Int) -> [RelayURL] {
    var first: [RelayURL] = []
    var reached: Set<PublicKey> = []
    while first.count < max(0, budget) {
      let candidates = plan.relays.filter { !first.contains($0) }
      let gains: [(relay: RelayURL, newAuthors: Int)] = candidates.map { relay in
        (relay, (plan.authorsByRelay[relay] ?? []).filter { !reached.contains($0) }.count)
      }
      let best = gains.min { lhs, rhs in
        lhs.newAuthors != rhs.newAuthors ? lhs.newAuthors > rhs.newAuthors : lhs.relay < rhs.relay
      }
      guard let best, best.newAuthors > 0 else { break }
      first.append(best.relay)
      reached.formUnion(plan.authorsByRelay[best.relay] ?? [])
    }
    return first + plan.relays.filter { !first.contains($0) }
  }
}

/// The chosen relays under the budget and the socket cap.
private struct Chooser {
  let budget: Int
  let socketCap: Int
  let reserved: Set<RelayURL>
  private(set) var chosen: [RelayURL] = []
  private var ranks: [RelayURL: Int] = [:]

  init(request: OutboxRequest) {
    budget = max(0, request.budget)
    socketCap = max(0, request.socketCap)
    reserved = request.reservedSockets
  }

  /// The relays the budget still allows.
  var room: Int { max(0, budget - chosen.count) }
  var hasRoom: Bool { room > 0 }

  func contains(_ relay: RelayURL) -> Bool { ranks[relay] != nil }

  func rank(_ relay: RelayURL) -> Int { ranks[relay] ?? .max }

  /// Choosing the relay keeps the plan within the budget and the sockets within the cap.
  func canChoose(_ relay: RelayURL) -> Bool {
    guard hasRoom, !contains(relay) else { return false }
    if reserved.contains(relay) { return true }
    return reserved.union(chosen).count < socketCap
  }

  mutating func choose(_ relay: RelayURL) -> Bool {
    guard canChoose(relay) else { return false }
    ranks[relay] = chosen.count
    chosen.append(relay)
    return true
  }
}
