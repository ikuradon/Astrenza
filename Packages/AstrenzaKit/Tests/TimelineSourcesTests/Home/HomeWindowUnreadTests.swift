import Foundation
import HomeTimeline
import NostrKit
import StoreCore
import Testing
import TimelineRows

@testable import TimelineSources

/// The unread range (decision 0002, "Unread badge"): passing the scan row reads none of the posts behind it. A post of
/// the range is read only once it was the reading position, from whichever side the reader came; the badge counts the
/// range's stored posts in one capped store count wherever they are, and the range is saved with the read marker.
///
/// Every test opens one store of notes, one per second from 1 to 900, at the saved post of second 50: the newest page
/// 900...801, the span 800...551 (250 posts), and the lower stretch 550...1 with the read marker at second 50.
@MainActor
struct HomeWindowUnreadTests {
  let world = HomeWindowWorld()
  /// Newest first: `all[0]` is second 900.
  let all: [Event]
  var time = 1.0

  init() {
    all = world.notes(1...900)
  }

  func post(_ second: Int64) -> Event { all[900 - Int(second)] }
  func row(_ second: Int64) -> TimelineRowID { HomeTimelineSource.rowID(post(second).id) }
  func order(_ second: Int64) -> HomeOrder { HomeWindowWorld.order(post(second)) }

  func saved(_ second: Int64, marker: Int64? = nil, range: HomeUnreadRange? = nil) -> HomeSavedPosition {
    HomeSavedPosition(post: post(second).id, offset: 0, marker: order(marker ?? second), unreadRange: range)
  }

  mutating func tick(_ source: HomeTimelineSource) {
    time += 1
    source.tick(now: time)
  }

  /// The reader reads `row` at the top of the list.
  mutating func read(_ row: TimelineRowID, _ source: HomeTimelineSource) {
    source.readingAnchor = TimelineAnchor(rowID: row, offset: 0)
    tick(source)
  }

  /// Opens the store at the saved post of second 50, reads up through the lower stretch to its newest post (550), past
  /// the scan row, to the post above the row (801): the marker moves across the span.
  private mutating func readUpPastTheScanRow(mutant: HomeTimelineMutant? = nil) throws -> HomeTimelineSource {
    let source = try world.open(saved: saved(50), mutant: mutant)
    #expect(source.materializer.shape.span?.total == 250)
    #expect(source.keptUnread == 850)
    for second in Int64(50)...550 { read(row(second), source) }
    #expect(source.keptUnread == 100 + 250)
    read(HomeTimelineSource.scanRowID, source)
    read(row(801), source)
    return source
  }

  /// The post above the scan row reaches the top: the span's 250 posts stay unread beside the 99 posts above the reader
  /// (the `rangeIgnored` mutant reads them as one marker does).
  @Test(arguments: [nil, HomeTimelineMutant.rangeIgnored])
  mutating func scrollingThePostAboveTheRowToTheTopKeepsTheSpanUnread(mutant: HomeTimelineMutant?) throws {
    let source = try readUpPastTheScanRow(mutant: mutant)
    if mutant != nil {
      #expect(source.keptUnread == 99, "the mutant kept the span unread: the check proves nothing")
      return
    }
    #expect(source.keptUnread == 99 + 250)
    #expect(source.unread.range == HomeUnreadRange(upper: order(801), lower: order(550)))
    #expect(source.savedPosition?.unreadRange == source.unread.range)
    #expect(try world.windowProblems(source).isEmpty)
  }

  /// The pill points up: the skipped posts are in its count until the reader is above them, and again when the reader
  /// comes back below them.
  @Test mutating func thePillCountsTheSkippedPostsOnlyWhileTheyAreAboveTheReader() throws {
    let source = try readUpPastTheScanRow()
    #expect(source.unreadCount == 99)
    read(HomeTimelineSource.scanRowID, source)
    read(row(550), source)
    #expect(source.unreadCount == 99 + 250)
    read(row(801), source)
    #expect(source.unreadCount == 99)
    source.reachedNewest()
    #expect(source.unreadCount == 0 && source.keptUnread == 0)
  }

  /// Newer-end taps bring the range's posts below the post above the row; reading down through them lowers the count
  /// by one per post (the `rangeShrinksFromBelowOnly` mutant moves the lower end up to the first of them: every post
  /// of the range reads at once).
  @Test(arguments: [nil, HomeTimelineMutant.rangeShrinksFromBelowOnly])
  mutating func readingDownThroughNewerEndLoadsLowersTheCountOneByOne(mutant: HomeTimelineMutant?) throws {
    let source = try readUpPastTheScanRow(mutant: mutant)
    var count = 99 + 250
    #expect(source.keptUnread == count)
    var lowered = true
    for tap in 0..<2 {
      source.loadGap(HomeTimelineSource.scanRowID, end: .newer)
      tick(source)
      #expect(source.keptUnread == count, "the load read posts")
      let top = Int64(800 - tap * 100)
      for second in stride(from: top, to: top - 100, by: -1) {
        read(row(second), source)
        count -= 1
        if source.keptUnread != count {
          lowered = false
          break
        }
      }
      if !lowered { break }
    }
    if mutant != nil {
      #expect(!lowered, "the mutant lowered the count one by one")
      return
    }
    #expect(lowered)
    #expect(source.keptUnread == 99 + 50)
    #expect(source.unread.range == HomeUnreadRange(upper: order(601), lower: order(550)))
    #expect(try world.windowProblems(source).isEmpty)
  }

  /// Back at the lower stretch's newest post, older-end taps bring the range's posts above it; reading up through them
  /// lowers the count by one per post (the `rangeIgnored` mutant counts none of them).
  @Test(arguments: [nil, HomeTimelineMutant.rangeIgnored])
  mutating func readingUpThroughOlderEndLoadsLowersTheCountOneByOne(mutant: HomeTimelineMutant?) throws {
    let source = try readUpPastTheScanRow(mutant: mutant)
    read(HomeTimelineSource.scanRowID, source)
    read(row(550), source)
    var count = 99 + 250
    var lowered = source.keptUnread == count
    for tap in 0..<2 where lowered {
      source.loadGap(HomeTimelineSource.scanRowID, end: .older)
      tick(source)
      #expect(source.keptUnread == count, "the load read posts")
      let bottom = Int64(551 + tap * 100)
      for second in bottom..<(bottom + 100) {
        read(row(second), source)
        count -= 1
        if source.keptUnread != count {
          lowered = false
          break
        }
      }
    }
    if mutant != nil {
      #expect(!lowered, "the mutant lowered the count one by one")
      return
    }
    #expect(lowered)
    #expect(source.keptUnread == 99 + 50)
    #expect(source.unread.range == HomeUnreadRange(upper: order(801), lower: order(750)))
    #expect(try world.windowProblems(source).isEmpty)
  }

  /// The position saved with its range, written to a read state store as the app writes it (read the state, change a
  /// part, write the whole) and read back: the relaunch restores the range and its count, and the range's posts above
  /// the restored post stay unread (the `rangeIgnored` mutant saved none).
  @Test(arguments: [nil, HomeTimelineMutant.rangeIgnored])
  mutating func aRelaunchRestoresTheRange(mutant: HomeTimelineMutant?) throws {
    let source = try readUpPastTheScanRow(mutant: mutant)
    read(row(550), source)
    source.loadGap(HomeTimelineSource.scanRowID, end: .older)
    tick(source)
    for second in Int64(551)...560 { read(row(second), source) }
    let position = try #require(source.savedPosition)
    var states = InMemoryStore()
    let account = HomeWindowWorld.alice.publicKey
    let before = states.readState(account: account, timeline: "home")
    states.saveReadState(position.readState(over: before), account: account, timeline: "home")
    let stored = HomeSavedPosition(
      post: position.post, offset: position.offset, state: states.readState(account: account, timeline: "home"))
    #expect(stored == position)

    let relaunched = try world.open(saved: stored, mutant: mutant)
    if mutant != nil {
      #expect(relaunched.keptUnread == 99, "the mutant restored the range: the check proves nothing")
      return
    }
    #expect(position.unreadRange == HomeUnreadRange(upper: order(801), lower: order(560)))
    #expect(relaunched.unread.range == position.unreadRange)
    #expect(relaunched.keptUnread == 99 + 240)
    #expect(try world.windowProblems(relaunched).isEmpty)
    read(row(561), relaunched)
    #expect(relaunched.keptUnread == 99 + 239)
  }

  /// The window around the reader shrinks to what it keeps (as a trim of the window does) while the reader reads down
  /// through the range: the range's posts below the reader's page move into the tail, and the count keeps them.
  @Test mutating func aWindowThatMovesRangePostsIntoTheTailKeepsTheCount() throws {
    let source = try readUpPastTheScanRow()
    source.loadGap(HomeTimelineSource.scanRowID, end: .newer)
    tick(source)
    for second in stride(from: Int64(800), through: 791, by: -1) { read(row(second), source) }
    #expect(source.keptUnread == 99 + 240)
    let kept = try #require(source.savedPosition)

    let narrowed = try world.open(saved: kept)
    #expect(narrowed.materializer.shape.tail.state == .unloaded)
    let range = try #require(narrowed.unread.range)
    let inRows = narrowed.rows.compactMap { narrowed.order($0.id) }.filter(range.contains).count
    #expect(inRows == 99, "790...692 stay rows")
    #expect(narrowed.keptUnread == 99 + 240, "the 141 posts 691...551 in the tail still count")
    #expect(try world.windowProblems(narrowed).isEmpty)
  }

  /// The jump to newest reads every post, the range's too: the range is not saved again.
  @Test mutating func theJumpClearsTheRange() throws {
    let source = try readUpPastTheScanRow()
    #expect(source.unread.range != nil)
    source.jumpToNewest()
    tick(source)
    #expect(source.keptUnread == 0)
    #expect(source.unread.range == nil)
    #expect(source.savedPosition?.unreadRange == nil)
    #expect(try world.windowProblems(source).isEmpty)
  }

  /// A relaunch after 700 more posts were stored opens on a new span above the saved range; the marker moving across it
  /// starts a second range, and the first one ends: its posts count as read.
  @Test mutating func aSecondRangeEndsTheFirst() throws {
    let source = try readUpPastTheScanRow()
    let first = try #require(source.savedPosition)
    let newer = world.notes(901...1_600)
    let row = { (second: Int64) in HomeTimelineSource.rowID(newer[1_600 - Int(second)].id) }
    let relaunched = try world.open(saved: first)
    #expect(relaunched.materializer.shape.span?.total == 199)
    #expect(relaunched.keptUnread == 600 + 199 + 250)
    read(row(1_301), relaunched)
    #expect(relaunched.keptUnread == 100 + 199 + 250)
    read(HomeTimelineSource.scanRowID, relaunched)
    read(row(1_501), relaunched)
    #expect(
      relaunched.unread.range
        == HomeUnreadRange(upper: HomeWindowWorld.order(newer[99]), lower: HomeWindowWorld.order(newer[299])))
    #expect(relaunched.keptUnread == 99 + 199)
    #expect(try world.windowProblems(relaunched).isEmpty)
  }

  /// A post stored inside the range and a deletion of one of its posts are counted by reading the range's count again,
  /// wherever the posts are (here in the span, with no row).
  @Test mutating func aBatchInsideTheRangeIsCountedAgain() throws {
    let source = try readUpPastTheScanRow()
    let arrival = HomeWindowWorld.alice.sign(createdAt: 600, kind: 1, content: "stored late inside the range")
    world.insert([arrival])
    try world.deliver([arrival], to: source)
    tick(source)
    #expect(source.keptUnread == 99 + 251)
    let deletion = world.deletion(of: [post(700), post(701)], at: 1_000)
    world.insert([deletion])
    try world.deliver([deletion], to: source)
    tick(source)
    #expect(source.keptUnread == 99 + 249)
    #expect(try world.windowProblems(source).isEmpty)
  }

  /// The read state written whole: a position without a marker keeps the stored one, and its range replaces the stored
  /// range, none removing it.
  @Test func aSavedPositionWritesTheWholeReadState() throws {
    let cursor = { (order: HomeOrder) in TimelineCursor(createdAt: order.createdAt, id: order.id) }
    let stored = TimelineReadState(
      marker: cursor(order(801)), unreadRange: UnreadRange(upper: cursor(order(801)), lower: cursor(order(550))))
    let withoutMarker = HomeSavedPosition(post: post(700).id, offset: 0)
    #expect(withoutMarker.readState(over: stored) == TimelineReadState(marker: cursor(order(801))))
    let moved = saved(
      700, marker: 850, range: HomeUnreadRange(upper: order(700), lower: order(550)))
    #expect(
      moved.readState(over: stored)
        == TimelineReadState(
          marker: cursor(order(850)), unreadRange: UnreadRange(upper: cursor(order(700)), lower: cursor(order(550)))))
    #expect(HomeSavedPosition(post: moved.post, offset: 0, state: moved.readState(over: stored)) == moved)
  }
}
