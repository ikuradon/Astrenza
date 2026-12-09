import Foundation
import HomeTimeline
import NostrKit
import StoreCore

/// What the home timeline reads from the store (decision 0002, M2b-6b): the first page, and the stored repost targets
/// of what the sync brings later. Works on any `EventStore` (the GRDB store in the app, the in-memory one in the
/// workload).
enum HomeStoreReads {
  /// Posts of the first page (measured in `HomeQueryTests`: the time index, no sort).
  static let pageLimit = 100

  /// The first page and what it needs: the newest `pageLimit` notes and reposts of `authors`, the stored deletions
  /// that may name them, their authors' profiles and the stored notes their reposts show. `cut`: the page reached its
  /// limit, so older posts stay in the store below the gap row.
  static func firstPage(_ store: any EventStore, authors: [PublicKey]) throws -> (events: [Event], cut: Bool) {
    guard !authors.isEmpty else { return ([], false) }
    let page = try store.timelineEvents(matching: Filter(authors: authors, kinds: [1, 6], limit: pageLimit))
    guard let oldest = page.last?.createdAt else { return ([], false) }
    let deletions = try store.events(matching: Filter(authors: authors, kinds: [5], since: oldest))
    let pageAuthors = Array(Set(page.map(\.pubkey))).sorted()
    var profiles = try store.events(matching: Filter(authors: pageAuthors, kinds: [0]))
    let targets = try repostTargets(of: page, in: store)
    let targetAuthors = Array(Set(targets.map(\.pubkey)).subtracting(pageAuthors)).sorted()
    if !targetAuthors.isEmpty { profiles += try store.events(matching: Filter(authors: targetAuthors, kinds: [0])) }
    return (deletions + profiles + targets + page, page.count == pageLimit)
  }

  /// `events` with the stored notes their reposts show (a target stored before its repost arrived).
  static func withRepostTargets(_ events: [Event], in store: any EventStore) throws -> [Event] {
    let targets = try repostTargets(of: events, in: store)
    return targets.isEmpty ? events : targets + events
  }

  private static func repostTargets(of events: [Event], in store: any EventStore) throws -> [Event] {
    let ids = Set(events.lazy.filter { $0.kind == 6 }.compactMap { Repost(event: $0)?.target?.id })
    guard !ids.isEmpty else { return [] }
    return try store.events(matching: Filter(ids: Array(ids).sorted(), kinds: [1]))
  }
}
