import AstrenzaCore
import NostrKit

/// What a relay says about itself in NIP-11 `limitation`. Absent fields mean "not advertised".
public struct RelayInformation: Hashable, Sendable {
  public var maxSubscriptions: Int?
  public var maxFilters: Int?
  public var maxLimit: Int?
  public var maxMessageLength: Int?
  /// It says that it compares sets (NIP-77).
  public var compares = false

  public init(maxSubscriptions: Int? = nil, maxFilters: Int? = nil, maxLimit: Int? = nil, maxMessageLength: Int? = nil)
  {
    self.maxSubscriptions = maxSubscriptions
    self.maxFilters = maxFilters
    self.maxLimit = maxLimit
    self.maxMessageLength = maxMessageLength
  }

  /// NIP-11 gives no default; decision 0002 uses 10 when `max_subscriptions` is absent.
  public static let defaultMaxSubscriptions = 10
}

/// What a relay is known not to serve (learned from its refusals).
public enum RelayClass: String, Hashable, Comparable, Sendable {
  /// Serves only NIP-50 search requests.
  case searchOnly = "search-only"
  /// Accepts events but serves no reads.
  case writeOnly = "write-only"

  public static func < (lhs: RelayClass, rhs: RelayClass) -> Bool { lhs.rawValue < rhs.rawValue }

  /// Whether such a relay does not serve a read with these filters.
  func refuses(_ filters: [Filter]) -> Bool { self != .searchOnly || filters.contains { $0.search == nil } }
}

/// Limits learned from a relay's refusals (decision 0002, "Transport"); persisted per relay by the shell. Every entry
/// except the rate ladder (which resets on the next success) carries the time it was last learned and expires after
/// `lifetime`, so one odd refusal text cannot pin a relay for good; the concurrency cap expires the same way (the
/// advertised value is then tried again) rather than probing upward.
public struct LearnedLimits: Hashable, Sendable {
  public enum Entry: Hashable, Sendable {
    case concurrencyCap
    case shape(FilterShape)
    case relayClass(RelayClass)
  }

  /// Concurrent subscriptions the relay accepted before it refused with "too many subscriptions".
  public var concurrencyCap: Int?
  /// Steps on the rate ladder per message type (`REQ`, `EVENT`, `COUNT`).
  public var rateLevel: [String: Int] = [:]
  /// How often the relay closed a request of each filter shape for a reason other than AUTH or rate.
  public var refusedShapes: [FilterShape: Int] = [:]
  public var classes: Set<RelayClass> = []
  /// When each entry was last learned.
  public var learnedAt: [Entry: Instant] = [:]

  public init() {}

  /// Every entry, whether or not it has a time.
  var entries: [Entry] {
    (concurrencyCap == nil ? [] : [.concurrencyCap]) + refusedShapes.keys.map { .shape($0) }
      + classes.map { .relayClass($0) }
  }

  /// Entries learned `lifetime` ago or earlier removed; nil when none had expired.
  public func expired(at now: Instant) -> LearnedLimits? {
    let stale = learnedAt.filter { now - $0.value >= Self.lifetime }.keys
    guard !stale.isEmpty else { return nil }
    var fresh = self
    for entry in stale { fresh.forget(entry) }
    return fresh
  }

  /// Entries restored without a time start their lifetime now.
  public mutating func stampUndated(at now: Instant) {
    for entry in entries where learnedAt[entry] == nil { learnedAt[entry] = now }
  }

  public mutating func forget(_ entry: Entry) {
    learnedAt[entry] = nil
    switch entry {
    case .concurrencyCap: concurrencyCap = nil
    case .shape(let shape): refusedShapes[shape] = nil
    case .relayClass(let relayClass): classes.remove(relayClass)
    }
  }

  /// How long a learned entry holds before the relay gets another chance.
  public static let lifetime = Interval.hours(24 * 7)

  /// A shape the relay closed this often is not sent to it again.
  public static let refusedShapeThreshold = 3

  public func isRefused(_ shape: FilterShape) -> Bool {
    refusedShapes[shape, default: 0] >= Self.refusedShapeThreshold
  }
}

/// The limits planning works with: advertised ones narrowed by learned ones.
public struct EffectiveLimits: Hashable, Sendable {
  public var maxSubscriptions: Int
  public var maxFilters: Int?
  public var maxLimit: Int?
  public var maxMessageLength: Int?
  public var compares: Bool

  public init(information: RelayInformation, learned: LearnedLimits) {
    compares = information.compares
    let advertised = information.maxSubscriptions ?? RelayInformation.defaultMaxSubscriptions
    maxSubscriptions = max(1, min(advertised, learned.concurrencyCap ?? advertised))
    maxFilters = information.maxFilters.map { max(1, $0) }
    // A value below 1 is no limit a relay could mean (it would refuse every request): treated as absent.
    maxLimit = information.maxLimit.flatMap { $0 > 0 ? $0 : nil }
    maxMessageLength = information.maxMessageLength.flatMap { $0 > 0 ? $0 : nil }
  }
}

/// The message a request goes out as.
public enum RequestOperation: String, Hashable, Sendable {
  case req = "REQ"
  case count = "COUNT"
  /// A fetch that leaves out what is known (`RequestSpec.known`), where the relay offers NIP-77.
  case compare = "NEG-OPEN"
}

public enum PlanningError: Error, Hashable, Sendable {
  case noFilters
  /// Every filter names its kinds (decision 0002).
  case filterWithoutKinds
  /// NEG and COUNT filters must not be able to match DM kinds 4 or 1059.
  case dmKindsInNegentropyOrCount
  case relayClass(RelayClass)
  /// The relay closed requests of this shape too often.
  case refusedShape(FilterShape)
  /// One filter is larger than the relay's message limit even with one author or id.
  case filterTooLarge
}

/// Turns the filters of a request into the REQs sent to one relay.
public enum RequestPlanner {
  /// Direct message kinds that NEG and COUNT filters may never match.
  public static let directMessageKinds: Set<Int> = [4, 1059]

  /// Kind classes a home filter is split into, so one busy kind cannot starve the others; kinds outside every
  /// class share one filter.
  public static let homeKindClasses: [[Int]] = [[1, 5, 6, 16], [7], [9735], [30023]]

  /// Longest subscription id this layer generates; used to size messages before the id is known.
  public static let maxSubscriptionIDLength = 24

  public static func validate(
    _ filters: [Filter], operation: RequestOperation, learned: LearnedLimits
  ) throws(PlanningError) {
    guard !filters.isEmpty else { throw .noFilters }
    for filter in filters {
      guard let kinds = filter.kinds, !kinds.isEmpty else { throw .filterWithoutKinds }
      if operation != .req, !directMessageKinds.isDisjoint(with: kinds) { throw .dmKindsInNegentropyOrCount }
    }
    if let relayClass = learned.classes.filter({ $0.refuses(filters) }).min() { throw .relayClass(relayClass) }
    for filter in filters where filter.search == nil && learned.isRefused(filter.shape) {
      throw .refusedShape(filter.shape)
    }
  }

  /// Validates, normalises (sorted lists for a stable identity, `limit` clamped to `max_limit`), optionally splits
  /// kind classes, and chunks the filters by `max_filters` and `max_message_length`. Each chunk is one REQ.
  public static func plan(
    _ filters: [Filter], operation: RequestOperation = .req, splitKindClasses: Bool = false,
    limits: EffectiveLimits, learned: LearnedLimits = LearnedLimits()
  ) throws(PlanningError) -> [[Filter]] {
    try validate(filters, operation: operation, learned: learned)
    var normalized: [Filter] = []
    for filter in filters {
      var filter = filter.normalized
      if let maxLimit = limits.maxLimit, let limit = filter.limit, limit > maxLimit { filter.limit = maxLimit }
      normalized += splitKindClasses ? split(filter, classes: homeKindClasses) : [filter]
    }
    return try chunk(normalized, operation: operation, limits: limits)
  }

  /// One filter per kind class present in `filter` (kinds outside every class together), each with the same limit.
  public static func split(_ filter: Filter, classes: [[Int]]) -> [Filter] {
    guard let kinds = filter.kinds else { return [filter] }
    var groups: [[Int]] = []
    var rest = kinds
    for kindClass in classes {
      let members = kinds.filter(kindClass.contains)
      guard !members.isEmpty else { continue }
      groups.append(members)
      rest.removeAll(where: kindClass.contains)
    }
    if !rest.isEmpty { groups.append(rest) }
    guard groups.count > 1 else { return [filter] }
    return groups.map { group in
      var part = filter
      part.kinds = group
      return part
    }
  }

  /// Greedy chunks of at most `max_filters` filters whose encoded message fits `max_message_length`; a filter that does
  /// not fit alone is split by halving its longest list (`authors` or `ids`).
  static func chunk(
    _ filters: [Filter], operation: RequestOperation, limits: EffectiveLimits
  ) throws(PlanningError) -> [[Filter]] {
    var pieces: [Filter] = []
    for filter in filters { pieces += try fit(filter, operation: operation, limits: limits) }
    var chunks: [[Filter]] = []
    var current: [Filter] = []
    for piece in pieces {
      let candidate = current + [piece]
      if !current.isEmpty,
        candidate.count > (limits.maxFilters ?? .max) || !fits(candidate, operation: operation, limits: limits)
      {
        chunks.append(current)
        current = [piece]
      } else {
        current = candidate
      }
    }
    if !current.isEmpty { chunks.append(current) }
    return chunks
  }

  private static func fit(
    _ filter: Filter, operation: RequestOperation, limits: EffectiveLimits
  ) throws(PlanningError) -> [Filter] {
    if fits([filter], operation: operation, limits: limits) { return [filter] }
    let authors = filter.authors ?? []
    let ids = filter.ids ?? []
    var first = filter
    var second = filter
    if authors.count >= ids.count, authors.count > 1 {
      first.authors = Array(authors[..<(authors.count / 2)])
      second.authors = Array(authors[(authors.count / 2)...])
    } else if ids.count > 1 {
      first.ids = Array(ids[..<(ids.count / 2)])
      second.ids = Array(ids[(ids.count / 2)...])
    } else {
      throw .filterTooLarge
    }
    return try fit(first, operation: operation, limits: limits) + fit(second, operation: operation, limits: limits)
  }

  static func fits(_ filters: [Filter], operation: RequestOperation, limits: EffectiveLimits) -> Bool {
    guard let maxLength = limits.maxMessageLength else { return true }
    return encodedLength(filters, operation: operation) <= maxLength
  }

  /// The length of the message with a subscription id of the longest length this layer uses.
  static func encodedLength(_ filters: [Filter], operation: RequestOperation) -> Int {
    let placeholder = String(repeating: "x", count: maxSubscriptionIDLength)
    let message: ClientMessage =
      switch operation {
      case .req: .req(subscriptionID: placeholder, filters: filters)
      case .count: .count(subscriptionID: placeholder, filters: filters)
      // The first message has 16 fingerprints with their bounds.
      case .compare:
        .negOpen(
          subscriptionID: placeholder, filter: filters.first ?? Filter(),
          initialMessage: String(repeating: "0", count: 2048))
      }
    return (try? message.encoded().count) ?? .max
  }
}
