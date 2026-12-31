import HomeTimeline
import NostrKit
import RelayCore
import StoreCore

/// A repost whose post is not stored: whether a timeline with a condition shows it is known once a lookup brought that
/// post. Until then it is neither shown nor counted.
public struct HomeWaitingRepost: Hashable, Sendable {
  public let order: HomeOrder
  public let target: PostName
  let hints: NoteHints
}

/// Home's reads (`HomeStoreReads`) for a timeline with a condition, or of anybody's posts that fit a filter. They walk the
/// posts in the store and hand on only those that fit, with the last post they looked at, so the next read goes on from
/// there. A count walks too, and judges each post as the rows are judged.
struct HomeNarrowReads {
  let store: any EventStore
  /// The posts it is a part of: Home's, those of the people somebody follows, or those a hashtag or a filter names. Of
  /// a search, those one of the relays found for it.
  let posts: Filter
  /// Of those the ones that one of these relays sent (`TimelineSubject.seenOn`); empty: all of them.
  let seenOn: Set<RelayURL>
  let account: PublicKey?
  let mutes: MuteRules
  /// `nil`: all of them fit.
  let condition: HomeCondition?
  let languages: PostLanguages
  /// Between two steps of a walk: lets go of the feed for a moment, and throws when the walk is to end.
  let pause: () async throws -> Void

  /// What a post must be sent by, and for; `nil`: whoever sent it.
  private func sent(_ filter: Filter) -> SentFilter? {
    seenOn.isEmpty
      ? nil : SentFilter(filter, by: seenOn, for: account.flatMap { TimelineSearch(posts, of: $0) })
  }

  /// Posts read at a time.
  static let step = 200
  /// The posts a read brings at least, while the store has them: a screen of small ones, and some.
  static let screenful = 30

  private var home: Filter {
    var home = posts
    if let kinds = condition?.kinds { home.kinds = posts.kinds?.filter(kinds.contains) }
    return home
  }
  /// Home of nobody: a read with no author walks the whole time index.
  private var isNobodys: Bool { posts.authors?.isEmpty == true }

  // MARK: Walking the store

  /// The posts a walk found, in the direction it went.
  struct Found {
    var posts: [Event] = []
    var waiting: [HomeWaitingRepost] = []
    /// The last post looked at.
    var readTo: HomeOrder?
    /// Nothing is left on the way.
    var reachedEnd = false
  }

  /// Walks from `place` (`nil`: from the newest post), down to second `floor` or up or down to `far`, until `wanted`
  /// posts fit.
  nonisolated(nonsending) func walk(
    from place: HomeOrder?, _ direction: TimelineDirection = .older, inclusive: Bool = false, to far: HomeOrder? = nil,
    floor: Int64? = nil, wanted: Int = screenful
  ) async throws -> Found {
    var found = Found()
    var (place, inclusive) = (place, inclusive)
    while !found.reachedEnd, found.posts.count < wanted {
      if found.readTo != nil { try await pause() }
      let (page, isLast) = try page(from: place, direction, inclusive: inclusive, to: far, floor: floor)
      let sorted = try sort(page)
      found.posts += sorted.fitting
      found.waiting += sorted.waiting
      found.reachedEnd = isLast
      guard let last = page.last else { break }
      (place, inclusive) = (last.homeOrder, false)
      found.readTo = place
    }
    return found
  }

  private func page(
    from place: HomeOrder?, _ direction: TimelineDirection, inclusive: Bool, to far: HomeOrder?, floor: Int64?
  ) throws -> (posts: [Event], isLast: Bool) {
    var filter = home
    filter.since = floor
    let read = try stored(filter, from: place, direction, inclusive: inclusive, limit: Self.step)
    let page = far.map { far in
      read.filter { direction == .older ? $0.homeOrder < far : far < $0.homeOrder }
    }
    return (page ?? read, read.count < Self.step || (page ?? read).count < read.count)
  }

  private func stored(
    _ filter: Filter, from place: HomeOrder?, _ direction: TimelineDirection, inclusive: Bool, limit: Int
  ) throws -> [Event] {
    let cursor = place.map(TimelineCursor.init)
    guard let sent = sent(filter) else {
      return try store.timelinePage(
        matching: filter, from: cursor, direction: direction, inclusive: inclusive, limit: limit)
    }
    return try store.timelinePage(
      matching: sent, from: cursor, direction: direction, inclusive: inclusive, limit: limit)
  }

  private struct Sorted {
    var fitting: [Event] = []
    /// The reposts nobody can judge yet.
    var waiting: [HomeWaitingRepost] = []
    /// The stored posts the reposts are about.
    let targets: [Event]
  }

  /// Which of `posts` fit.
  private func sort(_ posts: [Event]) throws -> Sorted {
    guard let condition else { return Sorted(fitting: posts, targets: []) }
    let ids = Set(posts.compactMap { Repost(event: $0)?.target?.id })
    let targets = ids.isEmpty ? [] : try store.events(matching: Filter(ids: ids.sorted()))
    let byID = Dictionary(targets.map { ($0.id, $0) }) { first, _ in first }
    var sorted = Sorted(targets: targets)
    for post in posts {
      let target = Repost(event: post)?.target?.id
      switch condition.judge(post, target: target.flatMap { byID[$0] }, languages: languages) {
      case .fits: sorted.fitting.append(post)
      case .doesNotFit: continue
      case .unknown:
        guard let card = HomePost(event: post)?.card else { continue }
        sorted.waiting.append(HomeWaitingRepost(order: post.homeOrder, target: card.name, hints: card.hints))
      }
    }
    return sorted
  }

  // MARK: The list's reads

  /// The window around `cursor`, as `HomeStoreReads.window`. Without a saved post it opens at Home's newest post, not at
  /// the newest that fits: the end goes on from there, and what is older may miss other authors' posts.
  nonisolated(nonsending) func window(
    around cursor: HomeOrder?, marker: HomeOrder?, limit: Int64? = nil, now: Int64 = HomeStoreReads.now()
  ) async throws -> HomeStoreWindow {
    // Nothing before `limit` shows. Without that bound a relay that sent nothing would be looked for in every event the
    // store holds, and all other reads would wait.
    var first = posts
    first.since = limit
    let newest =
      cursor != nil || isNobodys
      ? nil
      : try stored(first, from: nil, .older, inclusive: false, limit: 1).first?.homeOrder
    guard !isNobodys, let place = (cursor ?? newest).map({ min($0.createdAt, now) }) else {
      return HomeStoreWindow(read: HomeWindowRead(newest: [], tailUnloaded: false), limit: limit)
    }
    let below = try await walk(
      from: cursor, inclusive: true, floor: HomeStoreReads.floor(below: place, limit: limit))
    var read = HomeWindowRead(newest: below.posts, tailUnloaded: !below.reachedEnd)
    var edges = HomeWindowRead.Edges(lowest: below.readTo ?? cursor)
    var (waiting, spanUnread) = (below.waiting, 0)
    if let cursor {
      let above = try await walk(from: cursor, .newer, wanted: HomeStoreReads.aboveLimit)
      read.newest = above.posts.reversed() + below.posts
      waiting += above.waiting
      if !above.reachedEnd, let upper = above.readTo {
        let newest = try await walk(from: nil, to: upper)
        waiting += newest.waiting
        var left = HomeSpanCounts(total: 0, unread: 0)
        if !newest.reachedEnd, let edge = newest.readTo {
          left = try await count(between: edge, and: upper, marker: marker)
          waiting += left.waiting
          (edges.newest, edges.upper) = (edge, upper)
        }
        (read.newest, read.around, read.spanTotal) = (newest.posts, read.newest, left.total)
        spanUnread = left.unread
      }
    }
    read.edges = edges
    read.context = try HomeStoreReads.context(for: read.newest + read.around, in: store) { _ in false }
    var window = HomeStoreWindow(read: read, spanUnread: spanUnread, place: place, limit: limit)
    window.waiting = waiting
    return window
  }

  /// The next posts at the end of the list, down to the request's floor.
  nonisolated(nonsending) func older(
    _ request: HomeOlderRequest, hasProfile: (PublicKey) -> Bool
  ) async throws -> HomeOlderPage {
    guard !isNobodys else { return HomeOlderPage(events: [], context: [], reachedEnd: true) }
    let found = try await walk(from: request.below, floor: request.floor)
    let context = try HomeStoreReads.context(for: found.posts, in: store, hasProfile: hasProfile)
    var page = HomeOlderPage(events: found.posts, context: context, reachedEnd: found.reachedEnd)
    (page.readTo, page.waiting) = (found.readTo, found.waiting)
    return page
  }

  /// A tap on the scan row, as `HomeStoreReads.scan`.
  nonisolated(nonsending) func scan(_ request: HomeScanRequest) async throws -> HomeScanRead {
    guard !isNobodys else { return HomeScanRead(request: request, page: [], reachedEnd: true) }
    let isNewer = request.end == .newer
    let found =
      isNewer
      ? try await walk(from: request.above, to: request.below)
      : try await walk(from: request.below, .newer, to: request.above)
    var read = HomeScanRead(
      request: request, page: isNewer ? found.posts : found.posts.reversed(), reachedEnd: found.reachedEnd)
    read.waiting = found.waiting
    if !found.reachedEnd, let edge = found.readTo {
      let left = try await count(
        between: isNewer ? edge : request.above, and: isNewer ? request.below : edge, marker: request.marker)
      (read.remaining, read.spanUnread) = (left.total, left.unread)
      read.waiting += left.waiting
    }
    read.readTo = found.readTo
    read.context = try HomeStoreReads.context(for: found.posts, in: store) { _ in false }
    return read
  }

  /// A batch as a list with a condition takes it.
  struct Batch {
    var events: [Event]
    var waiting: [HomeWaitingRepost] = []
    /// The posts that do not fit: the cards that wait for one of them still take it.
    var rest: [Event] = []
  }

  /// A batch the sync stored: its posts that fit, and the stored reposts of those, which were not judged before.
  func batch(_ batch: [Event]) throws -> Batch {
    let arrived = batch.filter { $0.kind == 1 || $0.kind == 6 }
    let belongs = belongs
    var candidates = arrived.filter(belongs)
    candidates += try reposts(of: arrived, besides: Set(candidates.map(\.id))).filter(belongs)
    if let sent = sent(posts) {
      let ids = try store.sent(candidates.map(\.id), as: sent)
      candidates = candidates.filter { ids.contains($0.id) }
    }
    let sorted = try sort(candidates)
    let fitting = Set(sorted.fitting.map(\.id))
    return Batch(
      events: sorted.fitting + batch.filter { $0.kind != 1 && $0.kind != 6 }, waiting: sorted.waiting,
      rest: arrived.filter { !fitting.contains($0.id) })
  }

  /// `posts.admits`, with the people as a set: Home has a thousand of them.
  private var belongs: (Event) -> Bool {
    let people = posts.authors.map(Set.init)
    var others = posts
    others.authors = nil
    return { people?.contains($0.pubkey) != false && others.admits($0) }
  }

  /// The stored reposts of the posts among `arrived` that fit.
  private func reposts(of arrived: [Event], besides known: Set<EventID>) throws -> [Event] {
    guard let condition, condition.asksWhatIsReposted, !isNobodys, posts.kinds?.contains(6) != false else { return [] }
    let targets = arrived.filter { condition.allows($0, languages: languages) }.map(\.id.hex).sorted()
    guard !targets.isEmpty else { return [] }
    return try store.events(matching: Filter(authors: posts.authors, kinds: [6], tagValues: ["e": targets]))
      .filter { !known.contains($0.id) }
  }

  // MARK: Counts

  /// A count that walks down between two places, a step at a time.
  struct Count {
    var place: HomeOrder
    let lower: HomeOrder
    /// Posts newer than this one are unread; `nil`: all of them.
    var marker: HomeOrder?
    /// The posts that fit and their authors did not delete, muted ones included: what a read between them still brings.
    var total = 0
    /// Of them the unread ones somebody else wrote and nothing mutes.
    var unread = 0
    /// The reposts nobody can judge yet, which are not counted.
    var waiting: [HomeWaitingRepost] = []
    var isDone = false

    /// Without a marker none of a span's posts is unread.
    var spanCounts: HomeSpanCounts {
      var counts = HomeSpanCounts(total: total, unread: marker == nil ? 0 : unread)
      counts.waiting = waiting
      return counts
    }
  }

  private nonisolated(nonsending) func count(
    between upper: HomeOrder, and lower: HomeOrder, marker: HomeOrder?
  ) async throws -> HomeSpanCounts {
    var count = Count(place: upper, lower: lower, marker: marker)
    while !count.isDone {
      try step(&count)
      try await pause()
    }
    return count.spanCounts
  }

  func step(_ count: inout Count) throws {
    let (page, isLast) = try page(from: count.place, .older, inclusive: false, to: count.lower, floor: nil)
    let sorted = try sort(page)
    count.waiting += sorted.waiting
    let ids = sorted.fitting.map(\.id.hex).sorted()
    let deletions = ids.isEmpty ? [] : try store.events(matching: Filter(kinds: [5], tagValues: ["e": ids]))
    let muted = mutes.verdict(on: sorted.fitting + sorted.targets).ids
    for post in sorted.fitting where !HomeStoreReads.isDeleted(post, by: deletions) {
      count.total += 1
      let isMuted = muted.contains(post.id) || (Repost(event: post)?.target?.id).map(muted.contains) == true
      let isUnread = count.marker.map { post.homeOrder < $0 } ?? true
      if isUnread, !isMuted, post.pubkey != account { count.unread += 1 }
    }
    (count.total, count.unread) = (
      min(count.total, HomeStoreReads.countCap), min(count.unread, HomeStoreReads.countCap)
    )
    count.isDone = isLast || (count.marker == nil ? count.unread : count.total) == HomeStoreReads.countCap
    if let last = page.last { count.place = last.homeOrder }
  }
}

extension Event {
  var homeOrder: HomeOrder { HomeOrder(createdAt: createdAt, id: id) }
}

extension TimelineCursor {
  init(_ order: HomeOrder) { self.init(createdAt: order.createdAt, id: order.id) }
}
