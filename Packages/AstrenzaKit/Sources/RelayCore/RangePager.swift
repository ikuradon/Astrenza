import NostrKit

/// Pages one filter back in time on one relay as the relay will receive it (decision 0002, "Completeness"). The filter
/// is planned first, exactly as the request machine would plan it (kind classes, `max_filters`,
/// `max_message_length`, `max_limit`), and every planned filter piece gets a `PagerMachine` of its own: its own REQ,
/// cursor, limit and confirmation. A sparse piece can then never move a busy piece's cursor past events it has not
/// fetched. The range is complete only when every piece is; the first piece that stalls stalls the range.
///
/// A serial pager (a gap fill's, decision 0002 "Gap load") sends one planned REQ at a time: `.start` starts the first
/// piece only, and each piece that completes starts the next. Its pieces share one page count (`maxPages` for the whole
/// range, not per piece): the piece that would start with none left stalls the range on the page budget, so the later
/// pieces send nothing and their authors claim nothing.
public struct RangePager: Hashable, Sendable {
  public enum Input: Hashable, Sendable {
    case start
    /// The relay asked for AUTH and the user has not answered yet: nothing here can complete meanwhile.
    case authPending
    /// The relay's current limits (sent before each page, and when they change).
    case limits(EffectiveLimits)
    /// The events of a piece's last fetch and how it ended.
    case page(piece: Int, [Event], RequestOutcome)
  }

  public enum Command: Hashable, Sendable {
    case fetch(piece: Int, Filter)
    case completed(CoverageInterval)
    case stalled(PagerStall)
  }

  public let relay: RelayURL
  /// The filter as given (normalised, without `until` and `limit`): the shape the completed range is recorded for.
  public let filter: Filter
  public let upper: Int64
  public private(set) var pieces: [PagerMachine] = []
  public private(set) var status: PagerStatus = .idle
  private var planningError: PlanningError?
  /// The limits the pieces were planned with.
  public let plannedMaxLimit: Int?
  public let plannedMaxMessageLength: Int?
  /// One planned REQ at a time, under one page count.
  public let serial: Bool
  /// The page budget: of each piece, or of the whole range when serial.
  public let maxPages: Int

  /// `limits` and `learned` are the relay's, as its session plans with them; `knownCap` a page cap the relay showed
  /// before (`ObservedPageCaps`).
  public init(
    relay: RelayURL, filter: Filter, until upper: Int64, pageLimit: Int, limits: EffectiveLimits,
    learned: LearnedLimits = LearnedLimits(), knownCap: Int? = nil, splitKindClasses: Bool = false,
    maxPages: Int = 100, serial: Bool = false
  ) {
    self.relay = relay
    self.serial = serial
    self.maxPages = maxPages
    var base = filter.normalized
    base.until = nil
    base.limit = nil
    self.filter = base
    self.upper = upper
    plannedMaxLimit = limits.maxLimit
    plannedMaxMessageLength = limits.maxMessageLength
    // Plan with the window and limit every page carries, so each piece fits on its own at any `until`.
    var sizing = base
    sizing.until = upper
    sizing.limit = pageLimit
    do {
      let chunks = try RequestPlanner.plan(
        [sizing], splitKindClasses: splitKindClasses, limits: limits, learned: learned)
      pieces = chunks.flatMap { $0 }.map { piece in
        PagerMachine(
          relay: relay, filter: piece, until: upper, pageLimit: pageLimit, maxLimit: limits.maxLimit,
          knownCap: knownCap, maxPages: maxPages)
      }
    } catch {
      planningError = error
    }
  }

  /// The smallest page cap any piece proved, for `ObservedPageCaps`.
  public var provenCap: Int? { pieces.compactMap(\.provenCap).min() }

  /// The most events one answer held, over all pieces.
  public var largestPage: Int { pieces.map(\.largestPage).max() ?? 0 }

  public var seen: Set<EventID> { pieces.reduce(into: []) { $0.formUnion($1.seen) } }

  /// The requests every piece sent.
  public var pagesSent: Int { pieces.reduce(0) { $0 + $1.pagesSent } }

  public mutating func handle(_ input: Input) -> [Command] {
    switch input {
    case .start:
      guard status == .idle else { return [] }
      if let planningError { return stall(.refused("planning: \(planningError)")) }
      status = .paging
      var commands: [Command] = []
      for index in pieces.indices {
        commands += translate(pieces[index].handle(.start), piece: index)
        if serial { break }
      }
      return commands
    case .authPending: return stall(.auth)
    case .limits(let limits):
      guard limits.maxLimit != plannedMaxLimit || limits.maxMessageLength != plannedMaxMessageLength else { return [] }
      return stall(.limitsChanged)
    case .page(let piece, let events, let outcome):
      guard status == .paging, pieces.indices.contains(piece) else { return [] }
      return translate(pieces[piece].handle(.page(events, outcome)), piece: piece)
    }
  }

  /// The request piece `piece` just made goes out for `authors` only (`PagerMachine.narrow(to:)`).
  public mutating func narrow(_ piece: Int, to authors: [PublicKey]) {
    guard status == .paging, pieces.indices.contains(piece) else { return }
    pieces[piece].narrow(to: authors)
  }

  /// The request piece `piece` just made is not sent, and the piece asks nothing more (`PagerMachine.skip()`). What
  /// follows is what follows a piece that completed: the next piece's first request under the page count left, or the
  /// range's end once every piece is done.
  public mutating func skip(_ piece: Int) -> [Command] {
    guard status == .paging, pieces.indices.contains(piece) else { return [] }
    pieces[piece].skip()
    let done = CoverageInterval(relay: relay, shape: pieces[piece].filter.shape, since: since, until: upper)
    return translate([.completed(done)], piece: piece)
  }

  private mutating func translate(_ commands: [PagerMachine.Command], piece: Int) -> [Command] {
    var output: [Command] = []
    for command in commands {
      switch command {
      case .fetch(let page): output.append(.fetch(piece: piece, page))
      case .stalled(let reason): return output + stall(reason)
      case .completed:
        if serial, let next = pieces.firstIndex(where: { $0.status == .idle }) {
          // The next piece gets what the earlier ones left of the one page count.
          let left = maxPages - pagesSent
          guard left > 0 else { return output + stall(.pageBudget) }
          pieces[next].maxPages = left
          output += translate(pieces[next].handle(.start), piece: next)
          continue
        }
        guard pieces.allSatisfy({ $0.status == .done }) else { continue }
        status = .done
        output.append(.completed(CoverageInterval(relay: relay, shape: filter.shape, since: since, until: upper)))
      }
    }
    return output
  }

  private var since: Int64 { filter.since ?? 0 }

  private mutating func stall(_ reason: PagerStall) -> [Command] {
    guard status == .paging || status == .idle && reason != .auth else { return [] }
    status = .stalled(reason)
    return [.stalled(reason)]
  }
}
