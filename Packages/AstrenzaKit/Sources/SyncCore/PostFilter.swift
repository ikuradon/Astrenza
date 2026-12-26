import NostrKit
import RelayCore

/// What a timeline of the user's own asks relays for (docs/spec.md, "Timelines"): the posts some relays have, those that
/// fit a filter, or both.
public struct PostFilter: Hashable, Sendable {
  /// Notes and reposts: what the app shows as rows.
  public static let kinds = [1, 6]
  /// Of the relays named, so many are read, as of the account's own (`QueryPlanner.ownRelayLimit`).
  public static let relayLimit = QueryPlanner.ownRelayLimit
  /// People, hashtags and other values one filter may name: a longer one does not fit into a message many relays take.
  public static let valueLimit = 500

  /// Where it is read, and nowhere else; empty: on the account's own read relays. A search names them: its words go to
  /// no relay the user did not see.
  public let relays: [RelayURL]
  /// Kinds, people, tags and the words of a search, which only a relay can read. It says nothing of times or how many:
  /// the timeline asks for those itself.
  public let posts: Filter

  /// `nil` for one that names neither a relay nor anything a post must have, which would show whatever happens to be on
  /// this device, and for a search without a relay. `posts` as `read` gives it.
  public init?(relays: [RelayURL] = [], posts: Filter = Filter(kinds: kinds)) {
    guard posts == (try? Self.checked(posts).filter) else { return nil }
    let usable = RouteDiscovery.unique(relays.compactMap(Self.usable))
    guard usable.count == relays.count, usable.count <= Self.relayLimit,
      !usable.isEmpty || posts.search == nil && (posts.authors != nil || !posts.tagValues.isEmpty)
    else { return nil }
    (self.relays, self.posts) = (usable, posts)
  }

  /// A relay a timeline can be read from; an index relay holds no posts.
  public static func usable(_ relay: RelayURL) -> RelayURL? {
    RouteDiscovery.usableRelay(relay.string).flatMap { BootstrapRelays.isIndex($0) ? nil : $0 }
  }

  /// Anybody's posts: nobody is named.
  public var isOfAnybody: Bool { posts.authors == nil }

  // MARK: A filter as text

  /// Why a text is no filter for a timeline.
  public enum Problem: Error, Hashable, Sendable {
    /// Not a JSON object as NIP-01 has it, or nothing at all.
    case unreadable
    /// The field cannot hold this value, or none.
    case invalid(field: String)
    /// A field NIP-01 does not have.
    case unknown(field: String)
    /// `ids` asks for certain posts once; a timeline goes on.
    case notForTimelines(field: String)
    /// Several filters in one array.
    case several
    /// None of its kinds is a note or a repost.
    case noPosts
    case tooLong
  }

  /// What was left out of a filter that can be used all the same.
  public enum LeftOut: Hashable, Sendable, CaseIterable {
    /// Kinds that are neither notes nor reposts.
    case kinds
    /// `since`, `until` and `limit`.
    case range
  }

  public struct Reading: Hashable, Sendable {
    public var filter: Filter
    public var leftOut: Set<LeftOut> = []
  }

  /// Reads a filter as NIP-01 writes it, alone or in an array of one.
  public static func read(_ text: String) throws(Problem) -> Reading {
    let text = text.trimmingPrefix(while: \.isWhitespace)
    guard !text.isEmpty else { throw .unreadable }
    let filters: [Filter]
    do throws(NostrDecodingError) {
      filters = try Filter.list(json: text.utf8)
    } catch {
      throw Problem(error)
    }
    guard filters.count <= 1 else { throw .several }
    guard let filter = filters.first else { throw .unreadable }
    return try checked(filter)
  }

  private static func checked(_ filter: Filter) throws(Problem) -> Reading {
    if filter.ids != nil { throw .notForTimelines(field: "ids") }
    if filter.search?.allSatisfy(\.isWhitespace) == true { throw .invalid(field: "search") }
    if filter.authors?.isEmpty == true { throw .invalid(field: "authors") }
    if let name = filter.tagValues.first(where: \.value.isEmpty)?.key { throw .invalid(field: "#\(name)") }
    let values = (filter.authors?.count ?? 0) + filter.tagValues.values.reduce(0) { $0 + $1.count }
    guard values <= valueLimit else { throw .tooLong }
    var reading = Reading(filter: filter)
    let kinds = filter.kinds.map { asked in Self.kinds.filter(asked.contains) } ?? Self.kinds
    guard !kinds.isEmpty else { throw .noPosts }
    if filter.kinds?.allSatisfy(kinds.contains) == false { reading.leftOut.insert(.kinds) }
    if filter.since != nil || filter.until != nil || filter.limit != nil { reading.leftOut.insert(.range) }
    reading.filter.kinds = kinds
    (reading.filter.since, reading.filter.until, reading.filter.limit) = (nil, nil, nil)
    return reading
  }
}

extension PostFilter.Problem {
  fileprivate init(_ error: NostrDecodingError) {
    switch error {
    case .unknownFilterKey(let key): self = .unknown(field: key)
    case .invalidField(let field) where !field.contains(" "): self = .invalid(field: field)
    default: self = .unreadable
    }
  }
}
