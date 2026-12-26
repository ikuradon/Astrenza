import NostrKit

/// A relay address as the pool names it. Normalised only by the caller (the pool shell lower-cases the host and drops
/// a trailing slash before it builds one), so two values compare by their text.
public struct RelayURL: Hashable, Comparable, Sendable, CustomStringConvertible {
  public let string: String

  public init(_ string: String) {
    self.string = string
  }

  public static func < (lhs: RelayURL, rhs: RelayURL) -> Bool {
    lhs.string < rhs.string
  }

  public var description: String { string }
}

/// A filter without `since`, `until` and `limit`, with its lists sorted and deduplicated: the identity of what a
/// request asks for, independent of the time window (decision 0002, "Coverage per author"). Two filters that ask for
/// the same authors and kinds in any order have the same shape.
///
/// Tag names and values compare by their UTF-8 bytes, as relays and `Filter.matches` compare them, not by Swift's
/// canonical string equivalence (decision 0002, M2b-4 review): "café" precomposed and decomposed are two shapes, and
/// tag values are sorted and deduplicated by their bytes.
///
/// The words of a search (NIP-50) are part of it, as they were typed: what a search brought says nothing of the same
/// filter without them, nor of other words.
public struct FilterShape: Hashable, Comparable, Sendable, CustomStringConvertible {
  public let ids: [EventID]?
  public let authors: [PublicKey]?
  public let kinds: [Int]?
  public let tagValues: [String: [String]]
  public let search: String?

  public init(_ filter: Filter) {
    ids = filter.ids.map { Array(Set($0)).sorted() }
    authors = filter.authors.map { Array(Set($0)).sorted() }
    kinds = filter.kinds.map { Array(Set($0)).sorted() }
    tagValues = filter.tagValues.mapValues(Self.byBytes)
    search = filter.search
  }

  /// Values sorted by their bytes, each byte sequence once.
  static func byBytes(_ values: [String]) -> [String] {
    var seen: Set<[UInt8]> = []
    return values.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }.filter { seen.insert(Array($0.utf8)).inserted }
  }

  /// The tag conditions as bytes, for equality and hashing.
  private var tagBytes: [[UInt8]: [[UInt8]]] {
    var bytes: [[UInt8]: [[UInt8]]] = [:]
    for (name, values) in tagValues { bytes[Array(name.utf8)] = values.map { Array($0.utf8) } }
    return bytes
  }

  public static func == (lhs: FilterShape, rhs: FilterShape) -> Bool {
    lhs.ids == rhs.ids && lhs.authors == rhs.authors && lhs.kinds == rhs.kinds && lhs.tagBytes == rhs.tagBytes
      && lhs.search.map { Array($0.utf8) } == rhs.search.map { Array($0.utf8) }
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(ids)
    hasher.combine(authors)
    hasher.combine(kinds)
    hasher.combine(tagBytes)
    hasher.combine(search.map { Array($0.utf8) })
  }

  /// The shape as a filter (no time window, no limit).
  public var filter: Filter {
    Filter(ids: ids, authors: authors, kinds: kinds, tagValues: tagValues, search: search)
  }

  /// A stable text form, used for ordering and in logs: the filter JSON.
  public var description: String {
    (try? filter.jsonBytes()).flatMap { String(validating: $0, as: UTF8.self) } ?? "<invalid filter>"
  }

  /// Orders by the filter JSON's bytes.
  public static func < (lhs: FilterShape, rhs: FilterShape) -> Bool {
    lhs.description.utf8.lexicographicallyPrecedes(rhs.description.utf8)
  }
}

extension Filter {
  /// The filter with its lists sorted and deduplicated, so that equal requests encode to equal bytes.
  public var normalized: Filter {
    let shape = FilterShape(self)
    return Filter(
      ids: shape.ids, authors: shape.authors, kinds: shape.kinds, tagValues: shape.tagValues, since: since,
      until: until, limit: limit, search: search)
  }

  public var shape: FilterShape { FilterShape(self) }
}

extension Event {
  /// NIP-01 result order: newest first, and on equal `created_at` the lower id first. A relay that cuts a result at
  /// `limit` keeps the events this order lists first.
  public static func listedBefore(_ lhs: Event, _ rhs: Event) -> Bool {
    lhs.createdAt != rhs.createdAt ? lhs.createdAt > rhs.createdAt : lhs.id < rhs.id
  }
}
