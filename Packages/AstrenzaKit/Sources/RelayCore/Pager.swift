import AstrenzaCore
import NostrKit

/// A time range of one relay and filter shape that the relay is known to have sent completely, both ends inclusive
/// (`created_at` seconds).
public struct CoverageInterval: Hashable, Sendable, CustomStringConvertible {
  public let relay: RelayURL
  public let shape: FilterShape
  public let since: Int64
  public let until: Int64

  public init(relay: RelayURL, shape: FilterShape, since: Int64, until: Int64) {
    self.relay = relay
    self.shape = shape
    self.since = since
    self.until = until
  }

  public var description: String { "\(relay) \(shape) [\(since), \(until)]" }
}

/// Why a relay's paging stopped before the range was complete. Everything fetched so far stays partial.
public enum PagerStall: Hashable, Sendable {
  /// The relay wants AUTH (a refusal or a NIP-67 `auth` hint).
  case auth
  /// The connection went away.
  case unreachable
  /// The relay did not answer within the EOSE idle timeout.
  case silent
  /// The relay closed or refused the request.
  case refused(String)
  /// This second may hold more events than the relay returns in one page: paging cannot get past it.
  case saturatedSecond(Int64)
  /// The relay said `more` but a request brought nothing new.
  case relayHasMore
  /// The page budget ran out.
  case pageBudget
  /// The relay's limits changed since the range was planned (a page came back in several REQs, or `max_limit` or
  /// `max_message_length` differ): the caller starts a new pager with the new limits.
  case limitsChanged
}

public enum PagerStatus: Hashable, Sendable {
  case idle
  case paging
  case done
  case stalled(PagerStall)
}

/// Pages one filter back in time on one relay and decides when the range is complete (decision 0002, "Completeness"):
///
/// - Pages use `until` = the oldest `created_at` received, inclusive, and deduplicate by id, so events in the boundary
///   second are neither lost nor fetched forever.
/// - Complete only on a NIP-67 `finish` hint, or when a page brings nothing new and a follow-up with `until` =
///   oldest − 1 returns nothing. `more` and `auth` hints never complete: `finish` next to either in the same answer is
///   not final, and one `auth` hint keeps the whole range from completing (it ends stalled on AUTH instead). A timeout, CLOSED or a lost connection never
///   completes. Completion is decided on EOSE only. The range's oldest second has no older second to ask: an empty
///   answer there (a range of one second, or the inclusive retry of `since` after its events came) is followed by the
///   same second asked again, and only a second empty answer completes it (within the page budget; out of pages, it
///   stays partial).
/// - A boundary page that returns as many events as the relay's page cap, all already seen, means that second may hold
///   more than the relay returns: the range stays partial and the second is reported. The cap starts at the limit the
///   relay is sent (the page limit clamped to `max_limit`) or a smaller cap the relay showed before (`knownCap`), and is
///   lowered whenever a page is shown to have been cut short (a later request brought events it should have held),
///   which catches relays that silently return fewer than `limit`. A cap shown that way is `provenCap`, for the caller
///   to remember per relay (`ObservedPageCaps`).
/// - When the boundary second is `since` itself, the follow-up drops `since`: the boundary page again without it, and
///   if that brings only the boundary second, one older event (below `since`) proves the second was cut.
/// - Known limit (decision 0002): a silent cap never observed on the relay, cutting a second that is the oldest history
///   the relay holds that matches the filter, cannot be proven by REQ paging; such a range is marked complete.
public struct PagerMachine: Hashable, Sendable {
  public enum Input: Hashable, Sendable {
    case start
    /// The events of the last fetch (in arrival order) and how it ended.
    case page([Event], RequestOutcome)
  }

  public enum Command: Hashable, Sendable {
    case fetch(Filter)
    case completed(CoverageInterval)
    case stalled(PagerStall)
  }

  enum Waiting: Hashable, Sendable {
    case none
    case page(until: Int64)
    case confirm(boundary: Int64, boundaryCount: Int)
    /// The boundary page again without `since` (the boundary second is `since`).
    case boundaryWithoutSince(boundary: Int64, boundaryCount: Int)
    /// One event older than the boundary second, which is `since`.
    case olderThanSince(boundary: Int64, boundaryCount: Int)
    /// The range's oldest second asked again after an empty answer there.
    case emptyAgain(until: Int64)
  }

  public let relay: RelayURL
  /// Its authors narrow when a caller drops some before a request goes out (`narrow(to:)`, `skip()`).
  public private(set) var filter: Filter
  public let upper: Int64
  public let pageLimit: Int
  /// The limit each page is sent with: `pageLimit` clamped to the relay's `max_limit`.
  public let requestLimit: Int
  /// The page budget; a serial `RangePager` sets a later piece's to what the earlier pieces left before it starts.
  public internal(set) var maxPages: Int
  public private(set) var status: PagerStatus = .idle
  public private(set) var seen: Set<EventID> = []
  public private(set) var oldest: Int64?
  /// The most events the relay is believed to return in one page.
  public private(set) var capEstimate: Int
  /// The smallest page this relay was shown to cut short (it returned that many while more matched).
  public private(set) var provenCap: Int?
  public private(set) var saturatedSeconds: Set<Int64> = []
  /// The page size that showed each saturated second cut: a later, larger page disproves it.
  private var saturationProof: [Int64: Int] = [:]
  /// The most events one answer of this relay held.
  public private(set) var largestPage = 0
  public private(set) var pagesSent = 0
  /// The relay hinted `auth` on some page: what it sent may be filtered for an unauthenticated reader.
  public private(set) var authHinted = false
  private var waiting = Waiting.none
  /// Count of the previous page that brought new events, kept to detect a cut-short page.
  private var previousCount: Int?

  /// `filter` gives authors, kinds and an optional `since`; its `until` and `limit` are replaced. `maxLimit` is the
  /// relay's advertised `max_limit`, `knownCap` a page cap it showed before (`ObservedPageCaps`).
  public init(
    relay: RelayURL, filter: Filter, until upper: Int64, pageLimit: Int, maxLimit: Int? = nil, knownCap: Int? = nil,
    maxPages: Int = 100
  ) {
    self.relay = relay
    var base = filter.normalized
    base.until = nil
    base.limit = nil
    self.filter = base
    self.upper = upper
    self.pageLimit = pageLimit
    self.maxPages = maxPages
    requestLimit = max(1, min(pageLimit, maxLimit ?? .max))
    capEstimate = max(1, min(requestLimit, knownCap ?? .max))
  }

  private var since: Int64 { filter.since ?? 0 }

  public mutating func handle(_ input: Input) -> [Command] {
    switch input {
    case .start:
      guard status == .idle else { return [] }
      status = .paging
      return request(until: upper, waiting: .page(until: upper))
    case .page(let events, let outcome):
      guard status == .paging, waiting != .none else { return [] }
      let current = waiting
      waiting = .none
      if let reason = Self.stallReason(for: outcome) { return stall(reason) }
      if outcome.hints.contains(.auth) { authHinted = true }
      observe(events)
      switch current {
      case .boundaryWithoutSince(let boundary, let boundaryCount):
        return boundaryAnswered(events, boundary: boundary, boundaryCount: boundaryCount)
      case .olderThanSince(let boundary, let boundaryCount):
        if !events.isEmpty { cutShort(boundary: boundary, count: boundaryCount) }
        return finish()
      default: return received(events, outcome: outcome, after: current)
      }
    }
  }

  private mutating func received(_ events: [Event], outcome: RequestOutcome, after current: Waiting) -> [Command] {
    let limitUntil: Int64 =
      switch current {
      case .page(let until): until
      case .confirm(let boundary, _): boundary - 1
      case .emptyAgain(let until): until
      default: upper
      }
    let inRange = events.filter { $0.createdAt >= since && $0.createdAt <= limitUntil }
    let count = Set(inRange.map(\.id)).count
    let fresh = inRange.filter { seen.insert($0.id).inserted }
    if !fresh.isEmpty { learnCap(after: current) }
    if let freshOldest = fresh.map(\.createdAt).min() { oldest = min(oldest ?? freshOldest, freshOldest) }
    if outcome.allFinish, outcome.hints.isDisjoint(with: [.more, .auth]) { return finish() }
    if !fresh.isEmpty {
      previousCount = count
      return next(until: oldest ?? limitUntil)
    }
    return nothingNew(count: count, hints: outcome.hints, after: current)
  }

  /// New events arrived that an earlier page could have held: that page was cut short.
  private mutating func learnCap(after current: Waiting) {
    if let previousCount, previousCount < capEstimate { prove(cap: previousCount) }
    if case .confirm(let boundary, let boundaryCount) = current {
      // Older events exist although the boundary page returned only its own second: it was capped there.
      cutShort(boundary: boundary, count: boundaryCount)
    }
  }

  /// An answer larger than the cap estimate disproves it (a late event or a seeded cap lowered it wrongly): the estimate
  /// goes back to the request limit, and a proven cap or saturated second resting on a smaller page is dropped.
  private mutating func observe(_ events: [Event]) {
    let returned = Set(events.map(\.id)).count
    largestPage = max(largestPage, returned)
    guard returned > capEstimate else { return }
    capEstimate = requestLimit
    if let provenCap, provenCap < returned { self.provenCap = nil }
    for (second, proof) in saturationProof where proof < returned {
      saturationProof[second] = nil
      saturatedSeconds.remove(second)
    }
  }

  private mutating func markSaturated(_ second: Int64, count: Int) {
    saturatedSeconds.insert(second)
    saturationProof[second] = max(saturationProof[second] ?? 0, count)
  }

  private mutating func prove(cap: Int) {
    guard cap > 0 else { return }
    capEstimate = min(capEstimate, cap)
    provenCap = min(provenCap ?? cap, cap)
  }

  /// The page of the boundary second returned `count` events while older ones matched: that second was cut.
  private mutating func cutShort(boundary: Int64, count: Int) {
    prove(cap: count)
    markSaturated(boundary, count: count)
  }

  /// The boundary second (`since`) asked again without `since`. Events below it mean the relay had room past the
  /// second, so the second is whole; otherwise one older event decides.
  private mutating func boundaryAnswered(_ events: [Event], boundary: Int64, boundaryCount: Int) -> [Command] {
    let second = events.filter { $0.createdAt == boundary }
    let fresh = second.filter { seen.insert($0.id).inserted }
    if !fresh.isEmpty { prove(cap: boundaryCount) }
    if events.contains(where: { $0.createdAt < boundary }) { return finish() }
    let count = Set(second.map(\.id)).count
    if count >= capEstimate {
      markSaturated(boundary, count: count)
      return finish()
    }
    return request(until: boundary - 1, waiting: .olderThanSince(boundary: boundary, boundaryCount: count))
  }

  private mutating func nothingNew(count: Int, hints: Set<EOSEHint>, after current: Waiting) -> [Command] {
    if authHinted { return stall(.auth) }
    // The range's oldest second asked again after an empty answer is judged as the page it repeats: its seen events
    // still go through the saturation and boundary checks.
    let pageUntil: Int64? =
      switch current {
      case .page(let until), .emptyAgain(let until): until
      default: nil
      }
    if let until = pageUntil, count > 0, count >= capEstimate {
      // A full page of the boundary second, all seen: the second may hold more than the relay returns.
      let boundary = oldest ?? until
      markSaturated(boundary, count: count)
      return stall(.saturatedSecond(boundary))
    }
    if hints.contains(.more) { return stall(.relayHasMore) }
    guard let until = pageUntil else { return finish() }
    let boundary = oldest ?? until
    if boundary > since {
      return request(until: boundary - 1, waiting: .confirm(boundary: boundary, boundaryCount: count))
    }
    guard count > 0 else {
      // An empty answer at the range's oldest second has no older second below to confirm it, whether events came
      // before or not (an inclusive retry the relay answered short): only a second empty answer completes it.
      if case .emptyAgain = current { return finish() }
      guard pagesSent < maxPages else { return stall(.pageBudget) }
      return request(until: until, waiting: .emptyAgain(until: until))
    }
    return request(until: boundary, waiting: .boundaryWithoutSince(boundary: boundary, boundaryCount: count))
  }

  private mutating func next(until: Int64) -> [Command] {
    guard pagesSent < maxPages else { return stall(.pageBudget) }
    return request(until: until, waiting: .page(until: until))
  }

  private mutating func request(until: Int64, waiting next: Waiting) -> [Command] {
    pagesSent += 1
    waiting = next
    var page = filter
    page.until = until
    page.limit = requestLimit
    switch next {
    case .boundaryWithoutSince: page.since = nil
    case .olderThanSince:
      page.since = nil
      page.limit = 1
    default: break
    }
    return [.fetch(page)]
  }

  /// The request out asks only whether the page before it was cut: the confirmation below the page's oldest second,
  /// or one older event below `since`. Its empty answer completes the pager, which proves the range only for the
  /// authors that page named, so it must name them all (`narrow(to:)` is for the other requests).
  public var confirming: Bool {
    switch waiting {
    case .confirm, .olderThanSince: true
    default: false
    }
  }

  /// The request just made goes out for `authors` only, some of the filter's: the others are not asked again (a gap
  /// fill's authors its coverage holds by now, decision 0002 "Gap load"). Its later requests name `authors` only; what
  /// the earlier ones proved for the others is the caller's to keep.
  public mutating func narrow(to authors: [PublicKey]) {
    filter.authors = authors
  }

  /// The request just made is not sent, and nothing more is asked: it does not count against the page budget, and the
  /// pager ends done with no authors left, so its completion claims none (what its answered pages proved for them is
  /// the caller's to keep).
  public mutating func skip() {
    if waiting != .none { pagesSent = max(0, pagesSent - 1) }
    waiting = .none
    filter.authors = []
    status = .done
  }

  private mutating func finish() -> [Command] {
    if authHinted { return stall(.auth) }
    if let second = saturatedSeconds.max() { return stall(.saturatedSecond(second)) }
    status = .done
    return [.completed(CoverageInterval(relay: relay, shape: filter.shape, since: since, until: upper))]
  }

  private mutating func stall(_ reason: PagerStall) -> [Command] {
    status = .stalled(reason)
    return [.stalled(reason)]
  }

  /// Ends that are not EOSE stop paging; none of them proves anything complete.
  static func stallReason(for outcome: RequestOutcome) -> PagerStall? {
    for end in outcome.ends {
      switch end {
      case .eose: continue
      case .timedOut: return .silent
      case .interrupted: return .unreachable
      case .closed(let reason): return reason.prefix == .authRequired ? .auth : .refused(reason.raw)
      case .refused(let text): return text.lowercased().contains("auth") ? .auth : .refused(text)
      case .cancelled: return .refused("cancelled")
      case .counted, .compared: return .refused("unexpected answer")
      }
    }
    if outcome.ends.isEmpty { return .refused("no answer") }
    // One page is one filter; several ends mean the request machine split it with limits this pager was not planned
    // for, and merging the chunks could move the cursor past unfetched events.
    return outcome.ends.count > 1 ? .limitsChanged : nil
  }
}

/// Page caps relays were shown to cut at (`PagerMachine.provenCap`), kept in memory per relay so a later pager starts
/// from them. One proof can be wrong (an event that reached the relay between two pages looks like a cut page), so a cap
/// seeds pagers only once the same cap was proven twice, by two pagers; a different value starts over, and a page
/// larger than the cap drops it (`disprove`). An entry lives `LearnedLimits.lifetime` from its last proof.
public struct ObservedPageCaps: Hashable, Sendable {
  struct Entry: Hashable, Sendable {
    var cap: Int
    var proofs: Int
    var at: Instant
  }

  /// Proofs of the same cap needed before it seeds pagers.
  public static let proofsNeeded = 2

  private var entries: [RelayURL: Entry] = [:]

  public init() {}

  /// One pager proved this cap.
  public mutating func record(_ cap: Int, relay: RelayURL, at now: Instant) {
    if let entry = entries[relay], now - entry.at < LearnedLimits.lifetime, entry.cap == cap {
      entries[relay] = Entry(cap: cap, proofs: entry.proofs + 1, at: now)
    } else {
      entries[relay] = Entry(cap: cap, proofs: 1, at: now)
    }
  }

  /// The relay returned `returned` events in one answer: a smaller cap is wrong.
  public mutating func disprove(relay: RelayURL, returned: Int) {
    if let entry = entries[relay], entry.cap < returned { entries[relay] = nil }
  }

  /// The cap to seed a pager with: proven twice and not expired.
  public func cap(relay: RelayURL, now: Instant) -> Int? {
    guard let entry = entries[relay], now - entry.at < LearnedLimits.lifetime, entry.proofs >= Self.proofsNeeded
    else { return nil }
    return entry.cap
  }
}
