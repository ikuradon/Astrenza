import HomeTimeline
import NostrKit

/// The one count behind the unread badge and "N new" (decision 0002, UX-2 "Reading position and unread badge"). The
/// read marker is the newest post that was the reading position; every post newer than it, shown or held, is unread
/// ("↑ N"), and the top posts that arrived since "N new" was last acknowledged are the new ones among them, so "N new"
/// is never larger. Both fall as the user reads up; reading down never makes a post unread again.
struct HomeUnread: Sendable {
  /// The newest post read. `nil` until the timeline shows a post: every shown post then counts as read.
  private(set) var marker: HomeOrder?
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

  /// A restore's saved marker, or the newest post after a jump.
  mutating func setMarker(_ order: HomeOrder) { marker = order }

  /// A post was the reading position: the marker moves up to it when it is newer.
  mutating func read(_ order: HomeOrder) {
    if marker.map({ order < $0 }) ?? true { marker = order }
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
