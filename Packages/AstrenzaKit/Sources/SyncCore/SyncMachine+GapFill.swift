import AstrenzaCore
import NostrKit
import RelayCore

// Gap rows and loading them on demand (UX-3).
extension SyncMachine {
  /// Pages the missing pieces of the request's range (UX-3: loaded on demand) as fill number `fills` (its ranges and
  /// stops carry it), over the confirmed coverage with each open live stream's time counted, as the gap rows are
  /// computed (`homeGaps`): a stretch some relay already gave is never asked again, so each tap on a deep gap goes
  /// deeper. Not over the coverage asked for and not confirmed: a row whose write failed stays, and its tap must ask
  /// for it again.
  mutating func fillGap(_ request: GapFillRequest, _ output: inout [SyncCommand]) {
    fills += 1
    fillGap(request, as: fills, over: .confirmed, &output)
  }

  /// The coverage a fill pages over (`FillCoverage`), now: its pieces are planned from it, and each waiting piece is
  /// checked against it again when it goes out.
  func fillCoverage(_ basis: FillCoverage) -> CoverageSnapshot {
    switch basis {
    case .confirmed:
      var covered = coverage
      #if DEBUG
        if fillMutant == .fillOverAskedCoverage { covered = askedCoverage }
      #endif
      return withLiveTime(covered, unixNow: unixNow)
    case .asked: return askedCoverage
    }
  }

  /// Pages the request as fill number `fill` (a gap the user loads, or the automatic backfill's), for the pieces each
  /// relay has not completed in the coverage `basis` names. Each relay pages its pieces one after another
  /// (`FillQueue`): the newer end's newest first, the older end's slice oldest first, each paged newest first inside
  /// it. The window ends at now at the latest: nothing after now can have been fetched.
  mutating func fillGap(
    _ request: GapFillRequest, as fill: Int, over basis: FillCoverage, _ output: inout [SyncCommand]
  ) {
    let covered = fillCoverage(basis)
    guard pathAvailable, foreground else {
      let reason: PauseReason = pathAvailable ? .background : .networkPathDown
      output.append(.report(.paused(reason)))
      gapStops.append(.paused(reason), fills: [fill])
      return
    }
    guard var asked = request.asked(unixNow: unixNow) else { return }
    #if DEBUG
      if fillMutant == .olderAsksAboveSlice, case .older = request.end {
        asked = request.range.lowerBound...min(request.range.upperBound, unixNow)
      }
    #endif
    gapStops.noteAsked(asked, fill: fill)
    let order: GapPieces.Order = request.end == .newer ? .newestFirst : .oldestFirst
    var authors: [RelayURL: [PublicKey]] = [:]
    for relay in plan.relays { authors[relay] = relays[relay]?.authors ?? [] }
    let pieces = GapPieces.plan(range: asked, order: order, coverage: covered, relays: authors)
    for relay in plan.relays {
      guard let relayPieces = pieces[relay] else { continue }
      var plans = relayPieces.map { piece in
        RangePlan(
          relay: relay, purpose: .gap, authors: piece.authors, since: piece.range.lowerBound,
          until: piece.range.upperBound, fills: [fill])
      }
      #if DEBUG
        if fillMutant == .pieceClaimsAllAuthors {
          let all = (relays[relay]?.authors ?? []).filter { author in
            relayPieces.contains { $0.authors.contains(author) }
          }
          plans = plans.map {
            RangePlan(relay: relay, purpose: .gap, authors: all, since: $0.since, until: $0.until, fills: $0.fills)
          }
        }
      #endif
      queueFill(plans, fill: fill, over: basis, order: order, &output)
    }
  }

  /// The coverage with the time since each relay's live stream was sent counted for its authors while it runs on an
  /// open connection (`homeGaps`), or where the relay ended that of a search: what came since is no gap the relay left,
  /// it comes the next time it is asked.
  func withLiveTime(_ coverage: CoverageSnapshot, unixNow: Int64) -> CoverageSnapshot {
    var coverage = coverage
    for (relay, state) in relays where statuses[relay]?.link == .open || isResting(relay) {
      let ended = search.streamsEnded[relay] != nil
      guard state.live != nil || ended, var since = state.liveSent, !state.authors.isEmpty else { continue }
      if ended, let answered = search.answeredUntil[relay] { since = min(since, answered + 1) }
      guard since <= unixNow else { continue }
      let shape = Filter(authors: state.authors, kinds: config.kinds).shape
      coverage.record(CoverageInterval(relay: relay, shape: shape, since: since, until: unixNow))
    }
    return coverage
  }

  /// A gap fill the user asked for runs: its ranges page, or wait for retention while the path is up and the app is in
  /// the foreground. The gap row shows its loading state while it does (`Sync.fillGap`). The automatic backfill's
  /// ranges do not count (`isBackfilling`), nor do the end's slices (`isLoadingOlder`).
  public var isFillingGap: Bool {
    let backfill = backfill?.fill
    let slices = sliceFills
    let user = { (fills: [Int]) in fills.contains { $0 != backfill && !slices.contains($0) } }
    return ranges.values.contains { $0.purpose == .gap && user($0.fills) }
      || ((held.contains { $0.purpose == .gap && user($0.fills) }
        || fillQueues.values.contains { !$0.waiting.isEmpty && user($0.fills) }) && pathAvailable && foreground)
  }

  /// Gap fill `fill` runs (its ranges page, or wait for retention while paging may run): one fill waits for and
  /// reports only its own ranges, so a fill that completed is not held or failed by another that stalls.
  public func isFilling(_ fill: Int) -> Bool {
    ranges.values.contains { $0.fills.contains(fill) }
      || ((held.contains { $0.fills.contains(fill) }
        || fillQueues.values.contains { !$0.waiting.isEmpty && $0.fills.contains(fill) }) && pathAvailable
        && foreground)
  }

  /// The gaps of the home timeline in the window, from the coverage this machine holds.
  public func gaps(in window: ClosedRange<Int64>) -> GapReport {
    GapReport.compute(plan: plan, routes: routes, coverage: coverage, window: window)
  }

  /// The gaps of the home timeline from where it starts to `unixNow`. A live stream records its coverage only when its
  /// piece ends, so the time since a relay's live stream was sent counts as covered for its authors while it runs on
  /// an open connection; a relay that is down keeps that time as a gap until it resumes. Not from the stream's `since`:
  /// up to when it was sent, the stream returns only its newest page of what the relay stored (its limit), so posts
  /// made while the relay was away beyond that page stay a gap (UX-3).
  ///
  /// An author's gaps start at the window's start, or at its oldest stored coverage when that is below the window
  /// (`gapLowerBounds`), so every hole between the stretches the app covered within the reach is a gap row, on every
  /// launch: the older part of an absence too, which the resume does not page (only its newest pages) and a gap row
  /// loads only its own range of. A row below an author's oldest stored coverage, the part of a first resume cut short
  /// that the window no longer reaches, does not come back.
  public func homeGaps(unixNow: Int64) -> GapReport {
    homeGaps(unixNow: unixNow, over: coverage)
  }

  /// The gaps of the home timeline over `coverage` (`homeGaps(unixNow:)`).
  func homeGaps(unixNow: Int64, over recorded: CoverageSnapshot) -> GapReport {
    let window = windowStart...max(windowStart, unixNow)
    let coverage = withLiveTime(recorded, unixNow: unixNow)
    let answers = answers(over: recorded)
    let report = GapReport.compute(
      plan: plan, routes: routes, coverage: coverage, window: window, lowerBounds: gapLowerBounds(),
      unreachable: listedUnreachable, own: ownRelayGaps(floors: true), answers: answers)
    return withAskedSlices(report, over: coverage, answers: answers)
  }

  /// Authors the plan leaves unrouted as `unreachable` (their relays are all down) join `listedUnreachable`: listed,
  /// not gaps (decision 0002, "Gaps"), also once a cooldown ends and the plan reads them again, until a relay that reads
  /// them is open: a connection opening, or a plan that reads them from an open relay. One unrouted for another reason,
  /// or no longer followed, leaves it too.
  mutating func noteUnreachable() {
    for (author, reason) in plan.unrouted where reason == .unreachable { listedUnreachable.insert(author) }
    guard !listedUnreachable.isEmpty else { return }
    let follows = Set(plan.follows)
    listedUnreachable = listedUnreachable.filter { author in
      guard follows.contains(author), let reason = plan.unrouted[author] else {
        return follows.contains(author)
          && !(plan.relaysByAuthor[author] ?? []).contains { statuses[$0]?.link == .open }
      }
      return reason == .unreachable
    }
  }

  /// Where each author's gaps start: at its oldest stored coverage on its route relays when that is below the window's
  /// start, else at the window's start, and never before `reachStart`. Below the window nothing under the oldest
  /// coverage is a gap: the app never covered that time, so a row there would mark history, not a hole. Every hole above
  /// the floor in the union of the route relays' coverage is one, also the older part of an absence after a relaunch
  /// that did not load it: the floor comes from what the store holds, never from when the sync started, so such a row
  /// lasts until it is loaded or falls out of the reach. Inside the window the window's start counts, so the part of a
  /// first resume cut short below its pages keeps its row while the window reaches it. Coverage a clean-up cut away
  /// counts from where it was cut (`CoverageSnapshot.start(of:on:)`): the hole after it is one still. Authors without
  /// stored coverage there start at the window's start (they are left out).
  func gapLowerBounds() -> [PublicKey: Int64] {
    if let ownGapLowerBounds { return ownGapLowerBounds }
    var bounds: [PublicKey: Int64] = [:]
    for author in plan.follows {
      let starts = GapReport.routeRelays(of: author, plan: plan, routes: routes).compactMap {
        storedCoverage.start(of: author, on: $0)
      }
      guard let oldest = starts.min(), oldest < windowStart else { continue }
      bounds[author] = max(reachStart, oldest)
    }
    return bounds
  }
}

/// How one relay's part of a gap fill ended (decision 0002, "Gap load"): what the fill's stops say per relay, for a
/// rule that backs off a relay after it refused (the end of the timeline's slices).
public enum GapRelayEnd: Hashable, Sendable {
  /// Every piece completed.
  case complete
  /// The pages ran out: the pieces after the cut asked nothing.
  case cutByBudget
  /// The time ran out.
  case cutByTime
  /// The relay closed or refused a request, with its reason.
  case closed(String)
  /// A request ended refused `rate-limited`, with its reason. A `rate-limited` CLOSED that the transport answers by
  /// sending the request again ends nothing: it is in `GapStopLog.rateLimits(of:)`.
  case rateLimited(String)
  /// Any other stop (silent, unreachable, AUTH, a saturated second, paused, replanned...).
  case stopped(RangeStop)

  init(_ stop: RangeStop) {
    switch stop {
    case .stalled(.pageBudget): self = .cutByBudget
    case .timeLimit: self = .cutByTime
    case .stalled(.refused(let reason)):
      self = RelayReason(reason).prefix == .rateLimited ? .rateLimited(reason) : .closed(reason)
    default: self = .stopped(stop)
    }
  }
}

/// How gap fills stopped before they completed, in order (UX-3: the gap row shows why its load failed), with what each
/// fill asked for, how each relay's part ended and which relays rate-limited its requests (with the delay the relay
/// gave and the transport's wait, the latest per relay). A shell reads the stops of its fill (`stops(of:)`, by
/// `SyncMachine.fills`) when it ended; `count` and `stops(since:)` read every fill's. Only the newest `limit` stops,
/// and the stops of the newest `limit` fills and of the pinned ones (`pin`), are kept.
public struct GapStopLog: Hashable, Sendable {
  /// Stops logged since the machine started.
  public private(set) var count = 0
  private var recent: [RangeStop] = []
  private var byFill: [Int: [RangeStop]] = [:]
  private var askedByFill: [Int: ClosedRange<Int64>] = [:]
  private var endsByFill: [Int: [RelayURL: GapRelayEnd]] = [:]
  private var rateLimitsByFill: [Int: [RelayURL: RateLimit]] = [:]
  private var closesByFill: [Int: Set<RelayURL>] = [:]
  private var pinned: Set<Int> = []

  public static let limit = 64

  public init() {}

  mutating func append(_ stop: RangeStop, fills: [Int]) {
    count += 1
    recent.append(stop)
    if recent.count > Self.limit { recent.removeFirst(recent.count - Self.limit) }
    for fill in fills { byFill[fill, default: []].append(stop) }
    keepNewest(fills)
  }

  /// Fill `fill` asks for `range`.
  mutating func noteAsked(_ range: ClosedRange<Int64>, fill: Int) {
    askedByFill[fill] = range
    keepNewest([fill])
  }

  /// The relay's part of the fills ended.
  mutating func noteEnd(_ end: GapRelayEnd, relay: RelayURL, fills: [Int]) {
    for fill in fills { endsByFill[fill, default: [:]][relay] = end }
    keepNewest(fills)
  }

  /// The relay rate-limited a request of the fills.
  mutating func noteRateLimit(_ limit: RateLimit, relay: RelayURL, fills: [Int]) {
    for fill in fills { rateLimitsByFill[fill, default: [:]][relay] = limit }
    keepNewest(fills)
  }

  /// The relay closed a request of the fills (`CLOSED`, any reason), whether or not the request went on after it.
  mutating func noteClosed(relay: RelayURL, fills: [Int]) {
    for fill in fills { closesByFill[fill, default: []].insert(relay) }
    keepNewest(fills)
  }

  /// Keeps fill `fill`'s entries whatever fills come after it, until `unpin`: a running slice of the end reads its
  /// relays' ends, closes and rate limits only when it ends, and must find them.
  mutating func pin(_ fill: Int) {
    pinned.insert(fill)
  }

  mutating func unpin(_ fill: Int) {
    pinned.remove(fill)
  }

  private mutating func keepNewest(_ fills: [Int]) {
    guard let newest = fills.max() else { return }
    let oldest = newest - Self.limit
    byFill = kept(byFill, above: oldest)
    askedByFill = kept(askedByFill, above: oldest)
    endsByFill = kept(endsByFill, above: oldest)
    rateLimitsByFill = kept(rateLimitsByFill, above: oldest)
    closesByFill = kept(closesByFill, above: oldest)
  }

  private func kept<Value>(_ entries: [Int: Value], above oldest: Int) -> [Int: Value] {
    guard entries.keys.contains(where: { $0 <= oldest && !pinned.contains($0) }) else { return entries }
    return entries.filter { $0.key > oldest || pinned.contains($0.key) }
  }

  /// The stops of gap fill `fill`, in order.
  public func stops(of fill: Int) -> [RangeStop] {
    byFill[fill] ?? []
  }

  /// What gap fill `fill` asked for: the whole range up to now for the newer end, the slice for the older end.
  public func asked(of fill: Int) -> ClosedRange<Int64>? {
    askedByFill[fill]
  }

  /// How each relay's part of gap fill `fill` ended.
  public func ends(of fill: Int) -> [RelayURL: GapRelayEnd] {
    endsByFill[fill] ?? [:]
  }

  /// The relays that rate-limited a request of gap fill `fill`, with the latest limit each gave, whatever their end.
  public func rateLimits(of fill: Int) -> [RelayURL: RateLimit] {
    rateLimitsByFill[fill] ?? [:]
  }

  /// The relays that closed a request of gap fill `fill`, whatever came after it.
  public func closes(of fill: Int) -> Set<RelayURL> {
    closesByFill[fill] ?? []
  }

  /// Some relay stopped gap fill `fill` on its page budget or its time: more remains below what it brought there.
  public func cut(of fill: Int) -> Bool {
    ends(of: fill).values.contains { $0 == .cutByBudget || $0 == .cutByTime }
  }

  /// The stops logged after the log held `count` of them (the newest `limit` at most).
  public func stops(since count: Int) -> [RangeStop] {
    Array(recent.suffix(min(max(self.count - count, 0), recent.count)))
  }
}
