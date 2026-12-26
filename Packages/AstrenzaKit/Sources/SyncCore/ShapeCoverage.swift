import NostrKit
import RelayCore
import StoreCore

/// Completed ranges per relay and recorded filter shape, for any kinds and tag conditions (decision 0005, section 2:
/// the home snapshot judges author shapes of the home kinds only). A query is covered on a relay for a range when a
/// completed interval of that relay has a shape that implies it (`implies`): every event the query matches, the
/// recorded shape matches too, so the relay sent it.
///
/// A shape with `ids` is never recorded and never covers: an event asked for by id is stored or not.
public struct ShapeCoverage: Hashable, Sendable {
  public private(set) var ranges: [RelayURL: [FilterShape: [ClosedRange<Int64>]]] = [:]

  public init() {}

  /// Whether every event `query` matches is matched by `recorded`, for `author` alone when it is given: each condition
  /// the recorded shape has, the query has too, with a subset of its values. A recorded condition the query lacks (a
  /// tag, kinds, authors) narrows the recorded shape below the query, so it never covers it; a condition only the query
  /// has narrows the query and changes nothing. Values compare by UTF-8 bytes (two spellings of one string that Swift
  /// calls equal are two tag values to a relay). What a search finds is the relay's to say, so it covers the very same
  /// search and nothing else.
  public static func implies(_ recorded: FilterShape, _ query: FilterShape, author: PublicKey? = nil) -> Bool {
    guard recorded.ids == nil, query.ids == nil else { return false }
    return recorded.search == nil && query.search == nil
      ? impliesUnsearched(recorded, query, author: author) : recorded == query
  }

  private static func impliesUnsearched(_ recorded: FilterShape, _ query: FilterShape, author: PublicKey?) -> Bool {
    if let recordedAuthors = recorded.authors {
      if let author {
        guard recordedAuthors.contains(author), query.authors?.contains(author) ?? true else { return false }
      } else {
        guard let queried = query.authors, Set(queried).isSubset(of: recordedAuthors) else { return false }
      }
    }
    if let recordedKinds = recorded.kinds {
      guard let queried = query.kinds, Set(queried).isSubset(of: recordedKinds) else { return false }
    }
    for (name, values) in recorded.tagValues {
      guard let queried = query.tagValues[name] else { return false }
      guard Set(queried.map { Array($0.utf8) }).isSubset(of: Set(values.map { Array($0.utf8) })) else { return false }
    }
    return true
  }

  /// Adds a completed interval (overlapping and adjacent ranges of one shape merge). An `ids` shape is ignored.
  public mutating func record(_ interval: CoverageInterval) {
    guard interval.since <= interval.until, interval.shape.ids == nil else { return }
    let merged = ClosedRange.merged(
      (ranges[interval.relay]?[interval.shape] ?? []) + [interval.since...interval.until])
    ranges[interval.relay, default: [:]][interval.shape] = merged
  }

  /// Withdraws a claim: cuts its range from every recorded shape of its relay that may hold the same events
  /// (`FilterShape.mayShareEvents`, as the store does). It only ever removes coverage.
  public mutating func withdraw(_ interval: CoverageInterval) {
    guard interval.since <= interval.until, let shapes = ranges[interval.relay] else { return }
    for (shape, covered) in shapes where shape.mayShareEvents(with: interval.shape) {
      ranges[interval.relay]?[shape] = ClosedRange.cutting(interval.since...interval.until, from: covered)
    }
  }

  /// The ranges of the relay in which the query (for `author` alone when given) is covered, merged and sorted.
  public func covered(_ query: FilterShape, author: PublicKey? = nil, on relay: RelayURL) -> [ClosedRange<Int64>] {
    let shapes = (ranges[relay] ?? [:]).filter { Self.implies($0.key, query, author: author) }
    return ClosedRange.merged(shapes.values.flatMap { $0 })
  }

  /// Reads the coverage of the relays from the store: every recorded shape of each relay and its completed intervals.
  public static func load(
    from store: some CoverageStore, account: PublicKey, relays: [RelayURL]
  ) throws -> ShapeCoverage {
    var coverage = ShapeCoverage()
    for relay in Set(relays).sorted() {
      for shape in try store.filterShapes(relay: relay, account: account).sorted() {
        for range in try store.completedIntervals(relay: relay, shape: shape, account: account) {
          coverage.record(
            CoverageInterval(relay: relay, shape: shape, since: range.lowerBound, until: range.upperBound))
        }
      }
    }
    return coverage
  }
}
