import HomeTimeline
import NostrKit

/// Where the posts a load row's fill brought put the reader, when the list kept the row below them in place (decision
/// 0002, "Unread badge"): the reader did not scroll, so the post read last says nothing about the side they are on.
enum HomeFillEntry {
  /// The kept place is at or below the unread range's lower end: the reader's page is connected to it from below.
  case below
  /// The kept place lies strictly inside the range: unread posts stay on both sides of the reader.
  case inside
}

/// The one count behind the unread badge and "N new" (decision 0002, UX-2 "Reading position and unread badge"). The
/// read marker is the newest post that was the reading position; every post newer than it, shown or held, is unread
/// ("↑ N"), and the top posts that arrived since "N new" was last acknowledged are the new ones among them, so "N new"
/// is never larger. Both fall as the user reads up; reading down never makes a post unread again. Beside the marker,
/// the unread range: posts older than the marker that the reader was never shown at the top of the list, counted in
/// the store wherever they are (rows, the span or the tail).
struct HomeUnread: Sendable {
  /// The newest post read. `nil` until the timeline shows a post: every shown post then counts as read.
  private(set) var marker: HomeOrder?
  /// The unread range, below the marker. One at a time.
  private(set) var range: HomeUnreadRange?
  /// The range's stored posts as last counted (capped); 0 without a range.
  private(set) var rangeCount = 0
  /// The range changed, or a batch touched it, since its count was last asked for.
  private(set) var rangeCountStale = false
  /// The number of the last range count asked for: an answer to an earlier one is dropped.
  private(set) var rangeCountRequest = 0
  /// The post that was the reading position last, or a restore placed the list at: which side the reader enters the
  /// range from.
  private(set) var lastRead: HomeOrder?
  /// The post a fill made the reading position inside the range without moving an end (`HomeFillEntry.inside`): reported
  /// again, it still moves none.
  private var placedInside: HomeOrder?
  /// Top posts not shown yet (held, or released in the current tick), all unread: a deletion of one before it shows
  /// takes it out of the count.
  private(set) var unshown: Set<EventID> = []
  /// Top posts that arrived since the last acknowledgement (forgotten once read or gone).
  private(set) var arrived: Set<EventID> = []
  private(set) var unreadCount = 0
  private(set) var newCount = 0

  /// The first page's newest post is read on a first launch (a restore brings its own marker).
  mutating func started(newest: HomeOrder?) {
    if marker == nil { marker = newest }
  }

  /// A restore's saved marker.
  mutating func setMarker(_ order: HomeOrder) { marker = order }

  /// A restore places the list at `order` (its saved post, else the newest post read): the reader enters the range
  /// from there. A fallback below a saved post at the range's upper end comes from above, and moves that end.
  mutating func placed(at order: HomeOrder?) { lastRead = order }

  /// A rebuilt or restarted list takes over the read state of the list whose fallback holds: the marker, the range and
  /// the side the reader enters it from. That list read nothing while the fallback held, so its side is still where its
  /// own restore placed it (the saved post), while the new list's restore placed it at the fallback, which is no side.
  /// `keepsSide`: false for the `heldEntryDropped` mutant, which keeps the new list's own.
  mutating func takeOver(_ held: HomeUnread, keepsSide: Bool = true) {
    marker = held.marker
    setRange(held.range)
    if keepsSide { lastRead = held.lastRead }
  }

  /// The jump to newest: every post is read, the range's too.
  mutating func jumped(to newest: HomeOrder) {
    marker = newest
    setRange(nil)
  }

  /// A post was the reading position (decision 0002, "Unread badge"). Inside the range, the end on the side the reader
  /// came from moves to it: reading up from below it, the lower end; reading down from above it (the posts a newer-end
  /// load brought, or the posts below the scan row), the upper end; with no post read or placed before, the lower end.
  /// `entry`: this report follows a fill, not a scroll; from below it moves the lower end whichever post was read last
  /// (the posts between that end and the upper one were never shown), and inside it moves neither end.
  /// Newer than the marker, the marker moves up to it; when that moves the marker from below
  /// `spanEdge` (the top stretch's lower edge, while a span lies below it) to at or above it, the range becomes the posts
  /// between the marker's old place and that edge, and a range before it ends (its posts count as read). Returns
  /// whether the range changed. `fromBelowOnly`: the `rangeShrinksFromBelowOnly` mutant moves the lower end whichever
  /// side the reader came from.
  mutating func read(
    _ order: HomeOrder, spanEdge: HomeOrder?, entry: HomeFillEntry? = nil, fromBelowOnly: Bool = false
  ) -> Bool {
    let movesNoEnd = entry == .inside || (entry == nil && placedInside == order)
    placedInside = movesNoEnd ? order : nil
    defer { lastRead = order }
    if let range, range.contains(order) {
      guard !movesNoEnd else { return false }
      let fromAbove = entry == nil && !fromBelowOnly && lastRead.map { $0 < order } == true
      setRange(
        fromAbove
          ? HomeUnreadRange(upper: order, lower: range.lower) : HomeUnreadRange(upper: range.upper, lower: order))
      return true
    }
    guard let old = marker else {
      marker = order
      return false
    }
    guard order < old else { return false }
    marker = order
    guard let spanEdge, spanEdge < old, !(spanEdge < order) else { return false }
    setRange(HomeUnreadRange(upper: spanEdge, lower: old))
    return true
  }

  /// Sets the range (a restore's, a rebuilt list's, or one whose ends moved): its count is asked for again, and until
  /// the answer the last count stands; none counts 0.
  mutating func setRange(_ new: HomeUnreadRange?) {
    guard new != range else { return }
    range = new
    rangeTouched()
    if new == nil { rangeCount = 0 }
  }

  /// A batch or a deletion may have changed the range's stored posts: its count is asked for again (never added to).
  mutating func rangeTouched() {
    rangeCountRequest += 1
    rangeCountStale = range != nil
  }

  /// The range's count to ask for, once per change.
  mutating func takeRangeCountRequest() -> HomeRangeCountRequest? {
    guard rangeCountStale, let range else { return nil }
    rangeCountStale = false
    return HomeRangeCountRequest(range: range, number: rangeCountRequest)
  }

  /// The range's count as read; an answer to a request a later change overtook is dropped. Returns whether it applied.
  mutating func rangeCounted(_ count: Int, for request: HomeRangeCountRequest) -> Bool {
    guard request.number == rangeCountRequest, request.range == range else { return false }
    rangeCount = count
    return true
  }

  /// Top posts arrived (held or about to show); each is counted once.
  mutating func arrive(_ ids: [EventID]) {
    arrived.formUnion(ids.filter { unshown.insert($0).inserted })
  }

  /// A top post now has its row, or a deletion removed it before it showed.
  mutating func leftUnshown(_ id: EventID) { unshown.remove(id) }

  /// The pill's tap (and the badge's): the arrived posts are no longer new; they stay unread.
  mutating func acknowledge() { arrived.removeAll() }

  /// Counts again from the shown rows' orders, newest first (`nil` for a row that shows no post): the rows above the
  /// marker and the top posts not shown yet are unread, and the new ones are those among them that arrived since the
  /// last acknowledgement.
  mutating func recount(_ shown: some Sequence<HomeOrder?>) {
    var unread = unshown
    if let marker {
      for order in shown {
        guard let order else { continue }
        guard order < marker else { break }
        unread.insert(order.id)
      }
    }
    arrived.formIntersection(unread)
    unreadCount = unread.count
    newCount = arrived.count
  }
}
