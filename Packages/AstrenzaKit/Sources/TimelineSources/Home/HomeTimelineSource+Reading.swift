import Foundation
import HomeTimeline
import NostrKit
import TimelineRows

/// The reading position (decision 0002, UX-2 "Reading position and unread badge"): the relaunch restore, the position
/// to save, and the pill's jump to the newest post.
extension HomeTimelineSource {
  /// Restores a saved reading position once the first page's rows apply (call after `start(_:context:cut:)`), holding
  /// the restored post until the user first touches or scrolls the list (`HomeRestore.anchor(in:offByOne:)` picks the
  /// post); the posts above the saved read marker are unread, and those in the saved unread range. When the saved post
  /// is not shown, the post taking its place is a fallback: until the user acts, the saved position stays the one
  /// restored (`heldPosition`), so a relaunch before then tries the saved post again. So it does when no post can take
  /// its place, as in an empty list: the first one to come in would otherwise be saved and read at once.
  public func restore(_ restore: HomeRestore) {
    if let marker = restore.marker { unread.setMarker(marker) }
    unread.setRange(restore.unreadRange)
    unread.placed(at: restore.through)
    partGaps(at: restore.through)
    if subject == nil, gapJumps.opened == nil { gapJumps.opened = restore.marker?.createdAt }
    heldPosition = materializer.post(restore.saved.post) == nil ? restore.saved : nil
    lookForNew()
    guard let anchor = restore.anchor(in: materializer, offByOne: mutant == .restoreOffByOne) else { return }
    requestRestore(anchor, holdsPosition: true)
    restoreRequest = restore
  }

  /// A rebuilt or restarted timeline takes over the saved position the fallback of the one it replaces stands in for,
  /// with its read marker as it is (call after `start(_:context:cut:)` and any `restore(_:)`): the user has not acted
  /// on the new list either. Also when the new list restored nothing (its first page could not be read): its first
  /// reported post must neither be saved nor move the marker before the user acts. The unread range comes with the
  /// marker, and the side the reader enters it from (`HomeUnread.takeOver`).
  public func takeHeldPosition(from shown: HomeTimelineSource) {
    guard let held = shown.heldPosition else { return }
    heldPosition = held
    if shown.unread.marker != nil, mutant != .heldMarkerDropped {
      unread.takeOver(shown.unread, keepsSide: mutant != .heldEntryDropped)
      recount()
    }
  }

  /// What a rebuild of this list restores while a fallback holds (`nil` when none holds: the rebuild restores the
  /// position this list saves): the row the list keeps in place now (the reading position it reported) at its offset,
  /// or for a row that is no post (a gap row) the post `placedPost(near:)` picks, at its offset now; before the list
  /// placed its restore (a list built while Home was hidden, never shown), the post and offset it will place
  /// (`pendingRestore`, retargeted when its post went); with the read marker as it is. The saved position names the
  /// post a fallback stands in for, and restoring that would move the list under a reader who has not acted.
  public var heldRebuildRestore: HomeRestore? {
    guard heldPosition != nil else { return nil }
    if let pending = pendingRestore, pendingRestoreHolds, mutant != .heldRebuildIgnoresPending {
      guard let id = EventID(hex: pending.rowID.rawValue), let post = materializer.post(id) else { return nil }
      return HomeRestore(
        saved: HomeSavedPosition(
          post: id, offset: Double(pending.offset), marker: unread.marker, unreadRange: unread.range,
          floor: shownDownTo),
        order: post.order)
    }
    guard let anchor = readingAnchor else { return nil }
    let shown = savablePost(anchor.rowID).map { (id: $0, offset: anchor.offset) } ?? placedPost(near: anchor.rowID)
    guard let shown else { return nil }
    return HomeRestore(
      saved: HomeSavedPosition(
        post: shown.id, offset: Double(shown.offset), marker: unread.marker, unreadRange: unread.range,
        floor: shownDownTo),
      order: materializer.post(shown.id)?.order)
  }

  /// A relaunch restore whose post a deletion removed before its row showed (it never will, and the list reports no
  /// reading position while the restore waits): once the first page applied (`restore(_:)` follows `start`, so every
  /// tick after it), it moves to the nearest older post that has a row, at the ruler (`HomeRestore`'s fallback, among
  /// the posts shown: one still waiting as a late insert has no row; at the saved offset for a rebuild), else the oldest
  /// post shown; it is dropped only when no post has a row. Either way the saved post was not shown: what the list shows
  /// is a fallback (`heldPosition`).
  func retargetGoneRestore() {
    guard let anchor = pendingRestore, pendingRestoreHolds, index(of: anchor.rowID) == nil,
      let id = EventID(hex: anchor.rowID.rawValue), materializer.post(id) == nil
    else { return }
    // Whatever takes the restored post's place, or none, the saved post was not shown.
    if heldPosition == nil, let restore = restoreRequest { heldPosition = restore.saved }
    let shown = rows.compactMap { row in
      savablePost(row.id) != nil ? order(row.id).map { (id: row.id, order: $0) } : nil
    }
    let through = restoreRequest?.through
    guard let row = shown.first(where: { post in through.map { $0 < post.order } ?? false })?.id ?? shown.last?.id
    else {
      didRestore()
      return
    }
    let restore = restoreRequest
    requestRestore(TimelineAnchor(rowID: row, offset: restore?.replacementOffset ?? 0), holdsPosition: true)
    restoreRequest = restore
  }

  /// The position to save, with the read marker (`nil` before the list reported a reading position): the post the list
  /// reported, at its reported offset where it shows there (`shownPost(_:)`); or, when the reading position is a row
  /// that is not saved (a gap row, or a post whose deletion waits under R11), the post next to it where the list shows it
  /// now, else at the ruler (`placedPost(near:)`). While a fallback holds, the saved position it stands in for, as it
  /// was restored.
  public var savedPosition: HomeSavedPosition? {
    if let heldPosition, mutant != .fallbackSaved { return heldPosition }
    let anchor = readingAnchor
    let current =
      anchor.flatMap { savablePost($0.rowID) == nil && mutant != .gapAnchorStale ? placedPost(near: $0.rowID) : nil }
    return (current ?? readPost.map(shownPost)).map {
      HomeSavedPosition(
        post: $0.id, offset: Double($0.offset), marker: unread.marker, unreadRange: unread.range, floor: shownDownTo)
    }
  }

  /// The reported post at its reported offset where the list shows some of it there now, else at the ruler, where a
  /// relaunch puts a post saved where none of it shows. The list reports the post it holds (a relaunch's restored post,
  /// until the first touch) at the offset it was restored to, and that post can shrink above the ruler while another
  /// post shows below it, or a deletion of those waits under R11. Checked when the position is saved, not when it is
  /// reported: the list keeps holding the post where it is. The `heldOffScreen` mutant keeps the reported offset.
  func shownPost(_ post: (id: EventID, offset: CGFloat)) -> (id: EventID, offset: CGFloat) {
    let row = Self.rowID(post.id)
    guard mutant != .heldOffScreen, let rowPlacement, rowPlacement.rulerOffset(of: row) != nil,
      !rowPlacement.shows(row, atRulerOffset: post.offset)
    else { return post }
    return (post.id, 0)
  }

  /// The post a row shows, if it is saved as a reading position: shown and still stored (not a gap row, nor a post
  /// whose deletion waits under R11 or that is muted now, which a relaunch would not show).
  func savablePost(_ id: TimelineRowID) -> EventID? {
    guard case .post(let post) = modelsByID[id]?.content, materializer.post(post.id) != nil,
      !materializer.leaves(post.id)
    else { return nil }
    return post.id
  }

  /// The post saved for the row `id`, which is not saved itself: the nearest savable post below it, else (the row
  /// closes the loaded window) the nearest above it; at its offset in the list's layout now, never one reported
  /// earlier, where it shows there. Where none of it shows (the post above a post being read whose deletion waits, with
  /// that post's top at or above the ruler), at the ruler: the place the removal gives it when it applies, and a place
  /// that shows it after a relaunch, where the saved offset would show no post. `nil` without a list or a savable post.
  /// The `substituteOffScreen` mutant keeps the offset where none of the post shows.
  func placedPost(near id: TimelineRowID) -> (id: EventID, offset: CGFloat)? {
    guard let rowPlacement, let index = index(of: id) else { return nil }
    let ids = rowIDs
    let below = ids[(index + 1)...].lazy.compactMap { row in self.savablePost(row).map { (row, $0) } }.first
    let above = ids[..<index].reversed().lazy.compactMap { row in self.savablePost(row).map { (row, $0) } }.first
    guard let (row, post) = below ?? above, let offset = rowPlacement.rulerOffset(of: row) else { return nil }
    let shows = mutant == .substituteOffScreen || rowPlacement.shows(row, atRulerOffset: offset)
    return (post, shows ? offset : 0)
  }

  /// The pill's tap: ends a deceleration, and asks the next tick for the jump (after the top posts the momentum held are
  /// shown) and for the late changes that wait under R11.
  public func jumpToNewest() {
    releaseHeldPosition()
    showWaitingChanges()
    jumpRequested = true
    growthHold?.stopMomentum()
  }

  /// How far a list is that opens at its newest row: `ended` once what it opened with came (`opened()`).
  enum Opening {
    case none, running, ended
  }

  /// What came before the opening ended still counts to it, also when the list, on a tab not shown yet, takes it later.
  public var opensAtNewest: Bool {
    get { opening == .running || (opening == .ended && hasUnappliedChanges) }
    set { opening = newValue ? .running : .none }
  }

  /// What the list opened with came: from here on nothing moves it, unless it follows (`followsNewest`).
  public func opened() {
    if opening == .running { opening = .ended }
  }

  /// Only Home follows: it has a reading position, and at its top the reader has asked for the newest post.
  public var followsNewest: Bool { screen.countsUnread }

  /// The list is at its top because the user went there: every shown post is read, as after the pill's jump, the unread
  /// range's below the reader too.
  public func reachedNewest() {
    guard let newest = rows.lazy.compactMap({ self.order($0.id) }).first else { return }
    unread.jumped(to: newest)
    recount()
  }

  /// The newest post somebody else wrote is newer than the newest one read, whether it has its row yet or not.
  func lookForNew() {
    guard screen.countsUnread else { return }
    let newest = materializer.order.first { order in
      materializer.post(order.id).map { $0.author != account && !materializer.leaves(order.id) } ?? false
    }
    let isNew = unreadCount > 0 || (newest.flatMap { newest in unread.marker.map { newest < $0 } } ?? false)
    if hasNew != isNew { hasNew = isNew }
  }

  /// The reading position the list reported: its post is the one to save (for a row that is not saved, the post next
  /// to it), and the read marker moves up to it; while a fallback holds, neither.
  func read(_ anchor: TimelineAnchor) {
    let holds = heldPosition != nil
    // A shown post whose deletion waits under R11 is read too, but not saved (a relaunch would not show it).
    if !holds || mutant == .fallbackSaved {
      if let post = savablePost(anchor.rowID) {
        readPost = (post, anchor.offset)
      } else if mutant != .gapAnchorStale, let placed = placedPost(near: anchor.rowID) {
        readPost = placed
      }
    }
    guard let order = order(anchor.rowID), mutant != .unreadIgnoresReading, !holds || mutant == .fallbackMarksRead
    else { return }
    let spanEdge = mutant == .rangeIgnored ? nil : readerSpanEdge
    let entry = mutant == .fillReadAsAScroll ? nil : tapTokens.kept.flatMap(fillEntry)
    _ = unread.read(
      order, spanEdge: spanEdge, entry: entry, fromBelowOnly: mutant == .rangeShrinksFromBelowOnly)
    recount()
  }

  /// The list's restored row stopped holding (`reason`), or the user acted on the list: a touch or a user's scroll ends
  /// a fallback's hold. A removal of the fallback's row (the row below takes its place), an offset change the user did
  /// not make (an inset change) and a scripted scroll keep it: the user still has not read anything.
  public func restoredReferenceEnded(_ reason: RestoredReferenceEnd) {
    if reason.isUsers { profile?.moved = true }
    if reason.isUsers || mutant == .heldClearedByAnyEnd { releaseHeldPosition() }
  }

  /// The user acted (a touch, a scroll, the pill's tap, a gap row's tap): a fallback no longer stands in for the saved
  /// position, and the reading position the list reported is read now. Not in a list without a post, as at a pull there:
  /// nothing was read, and the first post to come in would take the saved place.
  func releaseHeldPosition() {
    guard heldPosition != nil, rows.contains(where: \.content.isPost) else { return }
    heldPosition = nil
    if let readingAnchor { read(readingAnchor) }
  }
}
