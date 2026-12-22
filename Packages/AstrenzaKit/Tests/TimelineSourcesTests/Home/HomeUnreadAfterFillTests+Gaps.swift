import Foundation
import HomeTimeline
import NostrKit
import Testing
import TimelineRows

@testable import TimelineSources

// Gap rows, and the kept rows that are no post.
extension HomeUnreadAfterFillTests {
  /// A gap from right above note `below`, whose row shows between it and the note above; returns its row.
  mutating func showGap(above below: Int, _ source: HomeTimelineSource) -> TimelineRowID {
    let lower = Int64(below * 10 + 1)
    source.gapLoadRequested = { _, _, _ in }
    source.showGaps([lower...(lower + 8)])
    tick(source)
    let id = HomeGap.rowID(lowerBound: lower)
    #expect(source.index(of: id).map { $0 + 1 } == source.index(of: row(below)))
    return id
  }

  /// The reader taps gap row `id` in the upper half; three posts land between the note `below` and the one above, and the
  /// gap closes. Returns the posts, newest first.
  mutating func tapGap(_ id: TimelineRowID, above below: Int, _ source: HomeTimelineSource) throws -> [Event] {
    tokens += 1
    source.loadRowTapped(Token.tap(id, .older, token: tokens))
    source.loadGap(id, end: .older)
    let brought = world.notes([5, 6, 7].map { Int64(below * 10 + $0) })
    try world.deliver(brought, to: source)
    tick(source)
    source.gapLoadEnded(id, failure: nil, gaps: [])
    tick(source)
    tick(source)
    #expect(
      source.index(of: id) == nil && brought.allSatisfy { source.index(of: HomeTimelineSource.rowID($0.id)) != nil })
    return brought
  }

  /// The reader came up from below past a gap row to the post above it, where the range ends: the posts the older end
  /// brings between them are unread, and those above the new reading position stay so, also after a relaunch. The
  /// `fillReadAsAScroll` mutant reads them.
  @Test(arguments: [nil, HomeTimelineMutant.fillReadAsAScroll])
  mutating func aGapRowConnectedFromBelowMovesTheLowerEnd(mutant: HomeTimelineMutant?) throws {
    let source = try open(at: 550, marker: 801, range: range(801, 550), mutant: mutant)
    for page in 0..<3 {
      tapScan(source)
      read((551 + page * 100)...min(650 + page * 100, 800), source)
    }
    let gap = showGap(above: 800, source)
    read(gap, source)
    read(row(801), source)
    #expect(source.unread.range == range(801, 800))
    #expect(source.unreadCount == 99)
    let brought = try tapGap(gap, above: 800, source)
    #expect(source.unreadCount == 99 + 3)
    #expect(!source.unreadOnBothSides(keeping: row(800)))
    report(HomeTimelineSource.rowID(brought[1].id), keeping: row(800), source)
    let lower = HomeWindowWorld.order(brought[1])
    if mutant != nil {
      #expect(source.unread.range == HomeUnreadRange(upper: lower, lower: order(800)), "the mutant kept the range")
      return
    }
    #expect(source.unread.range == HomeUnreadRange(upper: order(801), lower: lower))
    #expect(source.unreadCount == 99 + 1)
    let relaunched = try world.open(saved: source.savedPosition)
    #expect(relaunched.unreadCount == 99 + 1)
    read(HomeTimelineSource.rowID(brought[0].id), relaunched)
    #expect(relaunched.unreadCount == 99)
    #expect(try world.windowProblems(source).isEmpty)
  }

  /// A gap row inside the range, reached by reading down from above it after a relaunch: the posts below it were never
  /// shown, so the exception does not run, and both ends stay.
  @Test mutating func aGapRowReachedFromAboveIsUnreadOnBothSides() throws {
    let source = try open(at: 801, marker: 801, range: range(801, 550))
    read((751...800).reversed(), source)
    #expect(source.unread.range == range(751, 550))
    let gap = showGap(above: 750, source)
    let brought = try tapGap(gap, above: 750, source)
    #expect(source.unreadOnBothSides(keeping: row(750)))
    read(row(751), source)
    #expect(source.unread.range == range(751, 550))
    #expect(source.unreadCount == 99 + 200 + brought.count)
    #expect(try world.windowProblems(source).isEmpty)
  }

  /// A gap row right above the scan row, tapped by a reader inside a loaded page: the next post shown below the row is the
  /// range's lower end, but the span's unread posts lie between them.
  @Test mutating func aGapRowAboveTheScanRowIsUnreadOnBothSides() throws {
    let source = try readUpPastTheScanRow()
    source.loadGap(Self.scan, end: .newer)
    tick(source)
    read(row(703), source)
    source.showGaps([5_601...7_025])
    tick(source)
    let gap = HomeGap.rowID(lowerBound: 5_601)
    let index = try #require(source.index(of: gap))
    #expect(source.rowIDs[index + 1] == Self.scan)
    #expect(source.unreadOnBothSides(keeping: Self.scan))
  }

  /// A gap row outside the range changes nothing in it.
  @Test mutating func aGapRowBelowTheRangeChangesNothingInIt() throws {
    let source = try open(at: 300, marker: 801, range: range(801, 550))
    let gap = showGap(above: 300, source)
    let brought = try tapGap(gap, above: 300, source)
    #expect(!source.unreadOnBothSides(keeping: row(300)))
    report(HomeTimelineSource.rowID(brought[1].id), keeping: row(300), source)
    #expect(source.unread.range == range(801, 550))
    #expect(source.unreadCount == 99 + 250)
  }

  /// With no post below the kept row, the range may still reach into the posts the store keeps below the window.
  @Test mutating func aRangeThatReachesBelowTheWindowIsUnreadOnBothSides() throws {
    let source = try open(at: 801, marker: 801, range: range(801, 550))
    #expect(source.materializer.closed)
    #expect(source.unreadOnBothSides(keeping: HomeTimelineSource.gapRowID))
    let above = try open(at: 801, marker: 801, range: range(801, 790))
    #expect(!above.unreadOnBothSides(keeping: HomeTimelineSource.gapRowID))
  }
}
