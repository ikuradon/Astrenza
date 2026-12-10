import Foundation
import HomeTimeline
import NostrKit
import StoreCore

/// What the home timeline reads from the store (decision 0002, M2b-6b): the first page, and for it and every later
/// batch the sync stored, what the materializer needs to show those posts. The store applies no deletion and a stored
/// event is never fed again, so whatever is not read here alongside a post is never seen with it. Works on any
/// `EventStore` (the GRDB store in the app, the in-memory one in the workload).
enum HomeStoreReads {
  /// Posts of the first page (measured in `HomeQueryTests`: the time index, no sort).
  static let pageLimit = 100

  /// The first page and what it needs: the newest `pageLimit` notes and reposts of `authors` with their context
  /// (`context(for:in:hasProfile:)`). `cut`: the page reached its limit, so older posts stay in the store below the
  /// gap row.
  static func firstPage(_ store: any EventStore, authors: [PublicKey]) throws -> (events: [Event], cut: Bool) {
    guard !authors.isEmpty else { return ([], false) }
    let page = try store.timelineEvents(matching: Filter(authors: authors, kinds: [1, 6], limit: pageLimit))
    let context = try context(for: page, in: store) { _ in false }
    return (context + page, page.count == pageLimit)
  }

  /// `events` (a batch the sync stored) with its context from the store. `hasProfile`: the materializer already knows
  /// the author's profile (a newer one comes in a batch of its own).
  static func feed(
    _ events: [Event], in store: any EventStore, hasProfile: (PublicKey) -> Bool
  ) throws -> [Event] {
    let context = try context(for: events, in: store, hasProfile: hasProfile)
    return context.isEmpty ? events : context + events
  }

  /// What showing the notes and reposts among `events` needs from the store: the stored notes their reposts show,
  /// the stored deletions naming any of those posts or targets (kind 5 is kept forever, also for a note stored or
  /// evicted long ago), and the stored profiles of their authors and the targets' authors not known yet.
  static func context(
    for events: [Event], in store: any EventStore, hasProfile: (PublicKey) -> Bool
  ) throws -> [Event] {
    let posts = events.filter { $0.kind == 1 || $0.kind == 6 }
    guard !posts.isEmpty else { return [] }
    let targetIDs = Set(posts.lazy.filter { $0.kind == 6 }.compactMap { Repost(event: $0)?.target?.id })
    let targets =
      targetIDs.isEmpty ? [] : try store.events(matching: Filter(ids: targetIDs.sorted(), kinds: [1]))
    let named = Set(posts.map(\.id)).union(targetIDs).map(\.hex).sorted()
    let deletions = try store.events(matching: Filter(kinds: [5], tagValues: ["e": named]))
    let authors = Set(posts.map(\.pubkey) + targets.map(\.pubkey)).filter { !hasProfile($0) }.sorted()
    let profiles = authors.isEmpty ? [] : try store.events(matching: Filter(authors: authors, kinds: [0]))
    return deletions + profiles + targets
  }
}
