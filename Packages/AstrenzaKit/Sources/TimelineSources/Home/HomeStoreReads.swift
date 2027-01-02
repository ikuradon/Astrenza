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

  /// The window of a launch with the saved reading position `saved` (`nil`: none), and the restore to request once it
  /// applied: the saved post's order is read from the store (`nil` when the store no longer holds it).
  static func restoringWindow(
    _ store: any EventStore, authors: [PublicKey], account: PublicKey? = nil, muted: Set<PublicKey> = [],
    saved: HomeSavedPosition?, now: Int64 = HomeStoreReads.now()
  ) throws -> (window: HomeStoreWindow, restore: HomeRestore?) {
    let restore = saved.map { restore($0, in: store) }
    let window = try window(
      store, authors: authors, account: account, muted: muted, around: restore?.through, marker: restore?.marker,
      now: now)
    return (window, restore)
  }

  static func restore(_ saved: HomeSavedPosition, in store: any EventStore) -> HomeRestore {
    HomeRestore(saved: saved, order: (try? store.event(id: saved.post)).flatMap { $0?.homeOrder })
  }

  static func now() -> Int64 { Int64(Date().timeIntervalSince1970) }

  /// Posts read above the saved post when Home opens (decision 0005, section 6): fewer means the read reached the
  /// newest post, and the window is one stretch.
  static let aboveLimit = 500
  /// How far below the post Home opens at its window reaches at most: a day. The store can hold much older posts of a
  /// few authors (a profile the user visited, scrolled far down); shown next, they would stand where everyone else's
  /// posts are missing. The end reads on from there once it knows what the relays hold
  /// (`HomeTimelineSource+End.swift`).
  static let belowReach: Int64 = 86_400
  /// `limit`: the oldest second a list with posts of its own may show (`HomeFeed.restoringWindow`).
  static func floor(below place: Int64, limit: Int64? = nil) -> Int64 {
    max(max(.min + belowReach, place) - belowReach, limit ?? .min)
  }
  /// The span's counts stop here: the scan row and the badge show "999+" past 999.
  static let countCap = 1_000

  /// The window around `cursor` (the saved post's order, else the read marker's; `nil`: the newest page alone), each
  /// read its own transaction, the counts after the pages: the page at and below the cursor (`pageLimit`, inclusive),
  /// the posts above it (`aboveLimit`, exclusive), and when those did not reach the newest post, the newest page and the
  /// stored posts strictly between the two pages counted (`spanTotal`, and of them those newer than `marker` that
  /// neither `account` nor a `muted` person wrote, `spanUnread`), capped at `countCap`. A count of 0 (the pages touch or overlap) makes one
  /// stretch. Below the cursor (else the newest post) the window reaches `belowReach`, counted from `now` when that
  /// post is dated later, and nothing before `limit`. No author: nothing is read (a read with no author walks the whole
  /// time index).
  static func window(
    _ store: any EventStore, authors: [PublicKey], account: PublicKey? = nil, muted: Set<PublicKey> = [],
    around cursor: HomeOrder?, marker: HomeOrder?, limit: Int64? = nil, now: Int64 = HomeStoreReads.now()
  ) throws -> HomeStoreWindow {
    guard let cursor, !authors.isEmpty else {
      let first = try firstPage(store, authors: authors)
      let place = first.events.first.map { min($0.createdAt, now) }
      let page = within(first.events, from: place, limit: limit)
      return HomeStoreWindow(
        read: HomeWindowRead(
          newest: page, context: first.context, tailUnloaded: first.cut || page.count < first.events.count),
        place: place, limit: limit)
    }
    let home = homeFilter(authors)
    let (above, older) = try posts(around: cursor, store, matching: home, above: aboveLimit)
    let below = within(older, from: min(cursor.createdAt, now), limit: limit)
    var read = HomeWindowRead(
      newest: above + below, tailUnloaded: older.count == pageLimit || below.count < older.count)
    var spanUnread = 0
    if above.count == aboveLimit, let upper = above.first {
      let newest = try store.timelinePage(
        matching: home, from: nil, direction: .older, inclusive: false, limit: pageLimit)
      if let oldest = newest.last {
        let span = TimelineRange(upper: TimelineCursor(oldest), lower: TimelineCursor(upper))
        let counts = try spanCounts(
          store, authors: authors, others: others(authors, account, muted), span: span, marker: marker)
        (read.newest, read.around, read.spanTotal) = (newest, read.newest, counts.total)
        spanUnread = counts.unread
      }
    }
    read.context = try context(for: read.newest + read.around, in: store) { _ in false }
    return HomeStoreWindow(read: read, spanUnread: spanUnread, place: min(cursor.createdAt, now), limit: limit)
  }

  /// The stored posts around `cursor`, each page newest first: above it, `limit` at most, and from it down, `pageLimit`.
  static func posts(
    around cursor: HomeOrder, _ store: any EventStore, matching filter: Filter, above limit: Int
  ) throws -> (above: [Event], older: [Event]) {
    let place = TimelineCursor(createdAt: cursor.createdAt, id: cursor.id)
    let older = try store.timelinePage(
      matching: filter, from: place, direction: .older, inclusive: true, limit: pageLimit)
    let above = try store.timelinePage(
      matching: filter, from: place, direction: .newer, inclusive: false, limit: limit)
    return (above.reversed(), older)
  }

  /// The posts of `page` no more than `belowReach` older than `place`, and none before `limit`.
  private static func within(_ page: [Event], from place: Int64?, limit: Int64?) -> [Event] {
    guard let place else { return page }
    let floor = floor(below: place, limit: limit)
    return page.filter { $0.createdAt >= floor }
  }

  /// The next page at the end of the list: up to `pageLimit` posts below the request's cursor (`nil`: the newest), down
  /// to its floor.
  static func older(
    _ store: any EventStore, authors: [PublicKey], request: HomeOlderRequest, hasProfile: (PublicKey) -> Bool
  ) throws -> HomeOlderPage {
    guard !authors.isEmpty else { return HomeOlderPage(events: [], context: [], reachedEnd: true) }
    var home = homeFilter(authors)
    home.since = request.floor
    let page = try store.timelinePage(
      matching: home, from: request.below.map { TimelineCursor(createdAt: $0.createdAt, id: $0.id) },
      direction: .older, inclusive: false, limit: pageLimit)
    let context = try context(for: page, in: store, hasProfile: hasProfile)
    return HomeOlderPage(events: page, context: context, reachedEnd: page.count < pageLimit)
  }

  /// A tap on the scan row: a page of the span from `request.end` (`pageLimit` posts), cut at the span's far edge (a
  /// page has no upper bound: with fewer posts left it returns shown posts beyond the edge), then the span's counts
  /// read again between the edges the page leaves, and the page's context.
  static func scan(
    _ store: any EventStore, authors: [PublicKey], account: PublicKey? = nil, muted: Set<PublicKey> = [],
    request: HomeScanRequest
  ) throws -> HomeScanRead {
    guard !authors.isEmpty else { return HomeScanRead(request: request, page: [], reachedEnd: true) }
    let home = homeFilter(authors)
    let above = TimelineCursor(createdAt: request.above.createdAt, id: request.above.id)
    let below = TimelineCursor(createdAt: request.below.createdAt, id: request.below.id)
    var page: [Event]
    let range: TimelineRange
    switch request.end {
    case .newer:
      let read = try store.timelinePage(
        matching: home, from: above, direction: .older, inclusive: false, limit: pageLimit)
      page = read.filter { TimelineCursor($0).lists(before: below) }
      range = TimelineRange(upper: page.last.map(TimelineCursor.init) ?? above, lower: below)
    case .older:
      let read = try store.timelinePage(
        matching: home, from: below, direction: .newer, inclusive: false, limit: pageLimit)
      page = read.filter { above.lists(before: TimelineCursor($0)) }
      range = TimelineRange(upper: above, lower: page.last.map(TimelineCursor.init) ?? below)
      page.reverse()
    }
    let counts = try spanCounts(
      store, authors: authors, others: others(authors, account, muted), span: range, marker: request.marker)
    var result = HomeScanRead(request: request, page: page, reachedEnd: page.count < pageLimit)
    (result.remaining, result.spanUnread) = (counts.total, counts.unread)
    result.context = try context(for: page, in: store) { _ in false }
    return result
  }

  /// The span's two counts again (a batch or a deletion touched it).
  static func spanCounts(
    _ store: any EventStore, authors: [PublicKey], account: PublicKey? = nil, muted: Set<PublicKey> = [],
    request: HomeSpanCountRequest
  ) throws -> HomeSpanCounts {
    guard !authors.isEmpty else { return HomeSpanCounts(total: 0, unread: 0) }
    let span = TimelineRange(
      upper: TimelineCursor(createdAt: request.above.createdAt, id: request.above.id),
      lower: TimelineCursor(createdAt: request.below.createdAt, id: request.below.id))
    return try spanCounts(
      store, authors: authors, others: others(authors, account, muted), span: span, marker: request.marker)
  }

  /// The unread range's stored posts that their authors did not delete, the account's own and those by `muted` people
  /// left out, wherever the window has them (rows, the span or the tail): one count capped at `countCap`, less those
  /// the list left out for another mute.
  static func rangeCount(
    _ store: any EventStore, authors: [PublicKey], account: PublicKey? = nil, muted: Set<PublicKey> = [],
    request: HomeRangeCountRequest
  ) throws -> Int {
    let cursor = { (order: HomeOrder) in TimelineCursor(createdAt: order.createdAt, id: order.id) }
    let others = others(authors, account, muted)
    guard !others.isEmpty,
      let range = UnreadRange(upper: cursor(request.range.upper), lower: cursor(request.range.lower))
    else { return 0 }
    let count = try store.timelineCount(
      matching: homeFilter(others), between: TimelineRange(), newerThan: nil, unreadRange: range,
      cap: countCap + request.leftOut)
    return max(0, count - request.leftOut)
  }

  /// The stored posts strictly inside `span` that their authors did not delete, and of them those newer than
  /// `marker` that one of `others` wrote (none without a marker), each capped at `countCap`. The total counts what the
  /// span's pages will read, muted posts included, so it reaches 0 when they are done.
  private static func spanCounts(
    _ store: any EventStore, authors: [PublicKey], others: [PublicKey], span: TimelineRange, marker: HomeOrder?
  ) throws -> HomeSpanCounts {
    let total = try store.timelineCount(
      matching: homeFilter(authors), between: span, newerThan: nil, unreadRange: nil, cap: countCap)
    guard let marker, total > 0, !others.isEmpty else { return HomeSpanCounts(total: total, unread: 0) }
    let unread = try store.timelineCount(
      matching: homeFilter(others), between: span,
      newerThan: TimelineCursor(createdAt: marker.createdAt, id: marker.id), unreadRange: nil, cap: countCap)
    return HomeSpanCounts(total: total, unread: unread)
  }

  /// The authors whose posts count as unread. A count reads no text, so what is muted for its words still counts here.
  private static func others(
    _ authors: [PublicKey], _ account: PublicKey?, _ muted: Set<PublicKey>
  ) -> [PublicKey] {
    authors.filter { $0 != account && !muted.contains($0) }
  }

  private static func homeFilter(_ authors: [PublicKey]) -> Filter {
    Filter(authors: authors, kinds: [1, 6])
  }

  /// What showing the notes and reposts among `events` (the first page, or a batch the sync stored) needs from the
  /// store, fed to the materializer as context, apart from the posts. `hasProfile`: the materializer already knows the
  /// author's profile (a newer one comes in a batch of its own). It reads the stored notes their cards show (a quote's,
  /// a repost's target; any kind, since a quote card shows another kind as unsupported), and one level down the notes
  /// the quote cards of the reposts' targets show (a repost draws its target as a full post, quote card included), the
  /// notes the replies among all of these answer, the stored deletions naming any of them (kind 5 is kept forever, also
  /// for a note stored or evicted long ago), and the stored profiles not known yet of their authors and the people their
  /// texts mention. `activity`: the reactions and reposts among them are rows of their own (Mentions). `opened`: the post
  /// among them that has a card for each of its quotes.
  static func context(
    for events: [Event], opened: EventID? = nil, in store: any EventStore, activity: Bool = false,
    hasProfile: (PublicKey) -> Bool
  ) throws -> [Event] {
    let posts = events.flatMap { event in
      event.id == opened
        ? HomePost.opened(event) : HomePost(event: event, showsActivity: activity).map { [$0] } ?? []
    }
    guard !posts.isEmpty else { return [] }
    let names = { (posts: [HomePost]) in
      Set(posts.flatMap { [$0.card?.name, $0.answered.map { .id($0.id) }].compactMap(\.self) })
    }
    let shown = names(posts)
    let targets = try store.posts(named: shown)
    let repostTargets = Set(posts.compactMap(\.repostTarget))
    let drawnTargets = targets.filter(\.isDrawnAsPost).compactMap(HomePost.init(event:))
    let reposted = drawnTargets.filter { post in
      repostTargets.contains(.id(post.id)) || post.article.map { repostTargets.contains(.address($0.address)) } == true
    }
    let quotedBelow = names(reposted).subtracting(shown)
    let quoted = try store.posts(named: quotedBelow)
    let drawnQuotes = quoted.filter(\.isDrawnAsPost).compactMap(HomePost.init(event:))
    let named = shown.union(quotedBelow)
    let found = Set((posts + drawnTargets + drawnQuotes).map(\.id))
    let articles = Set((posts + drawnTargets + drawnQuotes).compactMap(\.article?.address))
    let deletions = try store.deletions(
      of: found.union(named.compactMap(\.id)), and: articles.union(named.compactMap(\.address)))
    let mentioned = (posts + drawnTargets + drawnQuotes).flatMap(\.mentions)
    let answered = (posts + reposted).compactMap(\.answered?.author)
    let people = Set(posts.map(\.author) + targets.map(\.pubkey) + quoted.map(\.pubkey) + mentioned + answered)
      .filter { !hasProfile($0) }.sorted()
    let profiles = people.isEmpty ? [] : try store.events(matching: Filter(authors: people, kinds: [0]))
    return deletions + profiles + quoted + targets
  }

  /// NIP-09: only its author takes an event back.
  static func isDeleted(_ entry: Event, by events: [Event]) -> Bool {
    events.contains { $0.deletes(entry) }
  }
}

/// The home timeline's first page as read from the store: the posts, the context they need (never shown as posts), and
/// whether the page reached its limit.
public struct HomeStorePage: Sendable {
  public let events: [Event]
  public let context: [Event]
  public let cut: Bool
  /// The muted ones among both.
  public var muted = HomeMuteVerdict.none
  /// A list with a condition: the reposts it cannot judge yet.
  public internal(set) var waiting: [HomeWaitingRepost] = []

  public init(events: [Event], context: [Event], cut: Bool) {
    self.events = events
    self.context = context
    self.cut = cut
  }
}
