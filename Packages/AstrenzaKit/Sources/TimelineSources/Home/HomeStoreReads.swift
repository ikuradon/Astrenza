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

  /// The first page and what it needs: the newest `pageLimit` notes and reposts of `authors`, and apart from them their
  /// context (`context(for:in:hasProfile:)`), which the materializer never shows as posts. `cut`: the page reached its
  /// limit, so older posts stay in the store below the gap row.
  static func firstPage(_ store: any EventStore, authors: [PublicKey]) throws -> HomeStorePage {
    guard !authors.isEmpty else { return HomeStorePage(events: [], context: [], cut: false) }
    let page = try store.timelineEvents(matching: Filter(authors: authors, kinds: [1, 6], limit: pageLimit))
    let context = try context(for: page, in: store) { _ in false }
    return HomeStorePage(events: page, context: context, cut: page.count == pageLimit)
  }

  /// The first page of a launch with the saved reading position `saved` (`nil`: none), and the restore to request once
  /// it applied: the saved post's order is read from the store (`nil` when the store no longer holds it).
  static func restoringFirstPage(
    _ store: any EventStore, authors: [PublicKey], saved: HomeSavedPosition?
  ) throws -> (page: HomeStorePage, restore: HomeRestore?) {
    let restore = saved.map { saved in
      HomeRestore(
        saved: saved,
        order: (try? store.event(id: saved.post)).flatMap { $0 }.map { HomeOrder(createdAt: $0.createdAt, id: $0.id) })
    }
    return (try firstPage(store, authors: authors, through: restore?.through), restore)
  }

  /// The first page of a relaunch that restores a reading position (decision 0002, UX-2): every post down to the saved
  /// one (its second included), then a page below it, at most `rowCap` posts; without a saved post, the first page.
  /// `cut`: the read reached a limit, so older posts stay in the store below the gap row.
  static func firstPage(
    _ store: any EventStore, authors: [PublicKey], through saved: HomeOrder?,
    rowCap: Int = HomeMaterializer.defaultRowCap
  ) throws -> HomeStorePage {
    guard let saved, !authors.isEmpty else { return try firstPage(store, authors: authors) }
    let above = try store.timelineEvents(
      matching: Filter(authors: authors, kinds: [1, 6], since: saved.createdAt, limit: rowCap))
    let room = min(pageLimit, rowCap - above.count)
    let below =
      room > 0
      ? try store.timelineEvents(
        matching: Filter(authors: authors, kinds: [1, 6], until: max(saved.createdAt, .min + 1) - 1, limit: room)) : []
    let page = above + below
    let context = try context(for: page, in: store) { _ in false }
    return HomeStorePage(events: page, context: context, cut: room <= 0 || below.count == room)
  }

  /// What showing the notes and reposts among `events` (the first page, or a batch the sync stored) needs from the
  /// store, fed to the materializer as context, apart from the posts. `hasProfile`: the materializer already knows the
  /// author's profile (a newer one comes in a batch of its own). It reads the stored notes their cards show (a quote's,
  /// a repost's target; any kind, since a quote card shows another kind as unsupported), and one level down the notes
  /// the quote cards of the reposts' targets show (a repost draws its target as a full post, quote card included), the
  /// stored deletions naming any of those posts or notes (kind 5 is kept forever, also for a note stored or evicted long
  /// ago), and the stored profiles of their authors and the cards' notes' authors not known yet.
  static func context(
    for events: [Event], in store: any EventStore, hasProfile: (PublicKey) -> Bool
  ) throws -> [Event] {
    let posts = events.filter { $0.kind == 1 || $0.kind == 6 }
    guard !posts.isEmpty else { return [] }
    let cardIDs = Set(posts.lazy.compactMap { HomePost(event: $0)?.card?.id })
    let targets = cardIDs.isEmpty ? [] : try store.events(matching: Filter(ids: cardIDs.sorted()))
    let repostTargets = Set(posts.lazy.filter { $0.kind == 6 }.compactMap { HomePost(event: $0)?.repostTarget })
    let quotedIDs = Set(
      targets.lazy.filter { $0.kind == 1 && repostTargets.contains($0.id) }.compactMap { HomePost(event: $0)?.card?.id }
    ).subtracting(cardIDs)
    let quoted = quotedIDs.isEmpty ? [] : try store.events(matching: Filter(ids: quotedIDs.sorted()))
    let named = Set(posts.map(\.id)).union(cardIDs).union(quotedIDs).map(\.hex).sorted()
    let deletions = try store.events(matching: Filter(kinds: [5], tagValues: ["e": named]))
    let authors = Set(posts.map(\.pubkey) + targets.map(\.pubkey) + quoted.map(\.pubkey)).filter { !hasProfile($0) }
      .sorted()
    let profiles = authors.isEmpty ? [] : try store.events(matching: Filter(authors: authors, kinds: [0]))
    return deletions + profiles + quoted + targets
  }
}

/// The home timeline's first page as read from the store: the posts, the context they need (never shown as posts), and
/// whether the page reached its limit.
public struct HomeStorePage: Sendable {
  public let events: [Event]
  public let context: [Event]
  public let cut: Bool

  public init(events: [Event], context: [Event], cut: Bool) {
    self.events = events
    self.context = context
    self.cut = cut
  }
}
