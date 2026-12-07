import AstrenzaCore
import NostrKit

/// One thing to look up on a relay.
public enum LookupKey: Hashable, Comparable, Sendable {
  /// The newest event of a replaceable kind by an author (kind 0 profiles, kind 10002 relay lists, kind 3 follows).
  case replaceable(kind: Int, author: PublicKey)
  /// An event by id (a quoted or referenced note), with the kinds it may have: every filter names its kinds.
  case event(EventID, kinds: [Int])

  public static func < (lhs: LookupKey, rhs: LookupKey) -> Bool {
    switch (lhs, rhs) {
    case (.replaceable(let lhsKind, let lhsAuthor), .replaceable(let rhsKind, let rhsAuthor)):
      (lhsKind, lhsAuthor.hex) < (rhsKind, rhsAuthor.hex)
    case (.event(let lhsID, let lhsKinds), .event(let rhsID, let rhsKinds)):
      (lhsKinds.lexicographicallyPrecedes(rhsKinds) || lhsKinds == rhsKinds && lhsID < rhsID)
    case (.replaceable, .event): true
    case (.event, .replaceable): false
    }
  }
}

/// Batches lookups for one relay (decision 0002, "Transport"): a window opens with the first lookup and flushes after
/// the at-least delay since the latest addition, but never later than the at-most bound since the window opened,
/// which later additions cannot move. A flush merges the keys into `authors` and `ids` unions, one filter per kind
/// (or kind set), as one fetch. Keys already in flight are not requested again.
public struct LookupBatcher: Hashable, Sendable {
  public struct Config: Hashable, Sendable {
    public var atLeast: Interval = .milliseconds(100)
    public var atMost: Interval = .milliseconds(500)
    public init() {}
  }

  public enum Input: Hashable, Sendable {
    case lookup([LookupKey])
    case flushTimer
    /// The fetch for a flushed batch ended (however it ended): its keys may be looked up again.
    case finished(RequestID)
  }

  public enum Command: Hashable, Sendable {
    case scheduleFlush(at: Instant)
    case fetch(RequestID, [Filter])
  }

  public let config: Config
  private let prefix: String
  public private(set) var pending: Set<LookupKey> = []
  public private(set) var inFlight: [RequestID: Set<LookupKey>] = [:]
  private var windowOpened: Instant?
  private var deadline: Instant?
  private var batchNumber = 0

  public init(config: Config = Config(), requestPrefix: String = "lookup") {
    self.config = config
    prefix = requestPrefix
  }

  public var inFlightKeys: Set<LookupKey> { inFlight.values.reduce(into: []) { $0.formUnion($1) } }

  public mutating func handle(_ input: Input, now: Instant) -> [Command] {
    switch input {
    case .lookup(let keys):
      let busy = inFlightKeys
      let fresh = keys.filter { !busy.contains($0) && !pending.contains($0) }
      guard !fresh.isEmpty else { return [] }
      pending.formUnion(fresh)
      let opened = windowOpened ?? now
      windowOpened = opened
      let next = min(now + config.atLeast, opened + config.atMost)
      deadline = next
      return [.scheduleFlush(at: next)]
    case .flushTimer:
      guard let deadline, now >= deadline, !pending.isEmpty else { return [] }
      return flush()
    case .finished(let id):
      inFlight[id] = nil
      return []
    }
  }

  private mutating func flush() -> [Command] {
    batchNumber += 1
    let id = RequestID("\(prefix)-\(batchNumber)")
    let keys = pending
    pending = []
    windowOpened = nil
    deadline = nil
    inFlight[id] = keys
    return [.fetch(id, Self.filters(for: keys))]
  }

  /// Authors merged per kind, ids merged per kind set; lists sorted for a stable filter identity.
  public static func filters(for keys: Set<LookupKey>) -> [Filter] {
    var authorsByKind: [Int: [PublicKey]] = [:]
    var idsByKinds: [[Int]: [EventID]] = [:]
    for key in keys.sorted() {
      switch key {
      case .replaceable(let kind, let author): authorsByKind[kind, default: []].append(author)
      case .event(let id, let kinds): idsByKinds[Array(Set(kinds)).sorted(), default: []].append(id)
      }
    }
    let authorFilters = authorsByKind.keys.sorted().map { kind in
      Filter(authors: authorsByKind[kind, default: []].sorted(), kinds: [kind])
    }
    let idFilters = idsByKinds.keys.sorted { $0.lexicographicallyPrecedes($1) }.map { kinds in
      Filter(ids: idsByKinds[kinds, default: []].sorted(), kinds: kinds)
    }
    return authorFilters + idFilters
  }
}

/// Names a request a caller submits to a relay; one request may go out as several REQs (chunks).
public struct RequestID: Hashable, Comparable, Sendable, CustomStringConvertible {
  public let raw: String
  public init(_ raw: String) { self.raw = raw }
  public static func < (lhs: RequestID, rhs: RequestID) -> Bool { lhs.raw < rhs.raw }
  public var description: String { raw }
}
