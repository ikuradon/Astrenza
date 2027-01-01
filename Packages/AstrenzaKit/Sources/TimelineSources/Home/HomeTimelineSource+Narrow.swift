import HomeTimeline
import NostrKit
import ResolverCore
import TimelineRows

/// What the list of a timeline with a condition (`HomeCondition`) keeps besides its rows.
struct HomeNarrowState {
  /// Which posts it is about, for the end row to say; `nil`: nothing narrows it but its hashtag.
  let condition: String?
  /// The sync's gaps as it reported them: the list's own (`reportedGaps`) join those between two of its posts.
  var gaps: [ClosedRange<Int64>] = []
  /// The reposts whose post is not stored, by their own id.
  var waiting: [EventID: HomeWaitingRepost] = [:]
  /// The posts whose lookup ended without them.
  var notFound: Set<PostName> = []

  /// So many slices in a row from the relays without a post the list shows, and the next one waits for a tap: as many
  /// as a profile's pages.
  static let fruitlessSlices = ProfileListState.fruitlessPages
  /// The posts of waiting reposts asked for at a time.
  static let lookups = 100
}

/// Home with fewer rows (docs/spec.md, "Timelines"). The feed leaves out what does not fit; the list does the rest that
/// comes with few posts far apart.
extension HomeTimelineSource {
  /// The list shows only some of the posts, those its feed hands it. `condition`: which, in the user's language. Call it
  /// before anything else.
  public func narrows(to condition: String? = nil) { narrow = HomeNarrowState(condition: condition) }

  /// A batch the sync stored, as the feed judged it (`HomeFeed.judged`).
  public func receive(_ page: HomeStorePage) {
    receive(page.events, context: page.context, muted: page.muted)
    if let waiting = narrow?.waiting, !waiting.isEmpty {
      let events = page.events + page.context
      let came = Set(events.map { .id($0.id) } + events.compactMap(\.articleAddress).map(PostName.address))
      narrow?.waiting = waiting.filter { !came.contains($1.target) }
    }
    wait(for: page.waiting)
  }

  // MARK: Reposts whose post is not stored

  func wait(for reposts: [HomeWaitingRepost]) {
    guard narrow != nil, !reposts.isEmpty else { return }
    for repost in reposts { narrow?.waiting[repost.order.id] = repost }
    resolverState.stale = true
  }

  /// Those whose place is among the rows on screen and near it: their posts are looked up like the ones of the rows
  /// there, and what comes is a batch like any other. Those that were looked up in vain come last, or they would keep
  /// the others from their turn for good.
  func waitingReposts(near window: TimelineResolveWindow) -> [HomeWaitingRepost] {
    guard let waiting = narrow?.waiting, !waiting.isEmpty else { return [] }
    let places = (window.visible + window.ahead).compactMap { indexByID[$0] }
    guard let first = places.min(), let last = places.max() else { return [] }
    let above = rows[..<first].last { $0.content.isPost }.flatMap { order($0.id) }
    let below = rows[(last + 1)...].first { $0.content.isPost }.flatMap { order($0.id) }
    let near = waiting.values.filter { repost in
      (above.map { $0 < repost.order } ?? true) && (below.map { repost.order < $0 } ?? true)
    }
    .sorted { $0.order < $1.order }
    let vain = narrow?.notFound ?? []
    let next = near.filter { !vain.contains($0.target) } + near.filter { vain.contains($0.target) }
    return Array(next.prefix(HomeNarrowState.lookups))
  }

  /// Lookups ended without what they asked for: the next ones have their turn.
  func lookupsEnded(_ results: [ResolveResult]) {
    guard let state = narrow, !state.waiting.isEmpty else { return }
    let ended = results.reduce(into: Set<PostName>()) { ended, result in
      if case .notes(let notFound, let failed) = result { ended.formUnion(notFound.union(failed)) }
    }
    let vain = state.notFound.union(ended.intersection(state.waiting.values.map(\.target)))
    guard vain.count > state.notFound.count else { return }
    narrow?.notFound = vain
    resolverState.stale = true
  }

  // MARK: Late posts

  /// Of the posts newer than every one shown, those with a gap row above their place. Home's newest post stands above
  /// that gap and makes them late inserts; a list that leaves it out would take them for new, and put them between two
  /// rows on screen.
  func belowTopGap(_ posts: [EventID]) -> [EventID] {
    guard narrow != nil, !posts.isEmpty, let top = visibleGaps().values.compactMap(gapKey).min() else { return [] }
    return posts.filter { id in materializer.post(id).map { top < HomeRowKey($0.order) } ?? false }
  }

  // MARK: Gaps

  func report(_ gaps: [ClosedRange<Int64>]) {
    let gaps = parted(gaps)
    reportedGaps = gaps
    narrow?.gaps = gaps
    joinGaps()
  }

  /// One gap row stands for all the gaps between two posts of the list: from the oldest end of the lowest to the newest
  /// end of the highest. A load of it asks only for what is missing there. Joined again whenever posts may have come
  /// between them.
  func joinGaps() {
    guard let narrow else { return }
    var joined: [ClosedRange<Int64>] = []
    for gap in narrow.gaps.sorted(by: { $0.lowerBound < $1.lowerBound }) {
      if let last = joined.last, isOneRow(last, gap) {
        joined[joined.count - 1] = last.lowerBound...max(last.upperBound, gap.upperBound)
      } else {
        joined.append(gap)
      }
    }
    reportedGaps = joined
  }

  /// Whether nothing of the list stands between the places of two gaps, or a load of both runs.
  private func isOneRow(_ lower: ClosedRange<Int64>, _ upper: ClosedRange<Int64>) -> Bool {
    if loadingGaps.values.contains(where: { $0.overlaps(lower) && $0.overlaps(upper) }) { return true }
    let shape = materializer.shape
    let edges = shape.span == nil ? [] : [shape.top.lower, shape.lower?.upper].compactMap { $0?.createdAt }
    guard !edges.contains(where: { lower.lowerBound < $0 && $0 <= upper.lowerBound }) else { return false }
    return postsAbove(lower.lowerBound) == postsAbove(upper.lowerBound)
  }

  /// How many posts stand above the row of a gap from `second` on.
  private func postsAbove(_ second: Int64) -> Int {
    let key = HomeGapKeys.key(gapSecond(second))
    var (low, high) = (0, materializer.order.count)
    while low < high {
      let middle = (low + high) / 2
      if materializer.order[middle] < key { low = middle + 1 } else { high = middle }
    }
    return low
  }
}
