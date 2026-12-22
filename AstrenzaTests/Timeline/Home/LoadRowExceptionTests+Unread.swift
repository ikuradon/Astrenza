import Foundation
import HomeTimeline
import NostrKit
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

// The unread range around the exception (decision 0002, "Unread badge" and "Gap load, Anchoring"): a fill the list
// anchored below moves the range's lower end, whichever post was read last, and with unread posts on both sides of the
// reader the exception does not run.
extension LoadRowExceptionTests {
  /// How a reader comes to stand above a load row with posts below it they were never shown.
  enum WayIn: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// A second tap on the scan row while the posts of the first, which landed below the row, are unread.
    case secondTap
    /// The status bar's tap past the posts an exception loaded, then back down to the scan row.
    case statusBar
    /// A flick that passes more than a row in one scroll event, then back down to the scan row.
    case flick
    /// Reading down from above to a gap row inside the range, after a relaunch.
    case gapRow

    var testDescription: String { rawValue }
  }

  /// A list with a load row, and the tap on it that applies its fill.
  @MainActor
  struct Reader {
    let sim: ContainerSimulation
    let source: HomeTimelineSource
    let row: TimelineRowID
    let tap: () -> Void

    /// The scan row of `window`.
    init(_ window: ScanRowTests.Window) {
      sim = window.sim
      source = window.source
      row = HomeTimelineSource.scanRowID
      tap = { _ = window.tap(HomeTimelineSource.scanRowID) }
    }

    /// The gap row of `list`; its load brings the slice's posts and leaves the rest of the gap.
    init(_ list: List) {
      sim = list.sim
      source = list.source
      row = Gap.gapID
      tap = {
        list.tap()
        list.deliver(Gap.olderPosts)
        list.end(gaps: [Gap.left])
        list.sim.idle(4)
      }
    }

    /// The post the list keeps in place now, as a reading position.
    var top: TimelineRowID? { sim.controller.compensationReference()?.id }

    var visibleHeight: CGFloat {
      sim.collectionView.bounds.height - sim.controller.barInsets.top - sim.controller.barInsets.bottom
    }

    /// The row right below the load row.
    func neighbour() throws -> TimelineRowID {
      let index = try #require(source.rowIDs.firstIndex(of: row), "the load row left")
      return try #require(index + 1 < source.rowIDs.count ? source.rowIDs[index + 1] : nil)
    }

    /// Scrolls, finger down, less than half a row a frame, so every row on the way is the reading position once, until
    /// the load row's top is a quarter down the visible area.
    func readToTheRow() throws {
      sim.beginSetup("read")
      sim.momentum.isTracking = true
      for _ in 0..<4_000 {
        let now = try #require(sim.offset(of: row), "the load row is not laid out")
        let delta = now - visibleHeight / 4
        guard abs(delta) >= 1 else { break }
        sim.step(scroll: max(-20, min(20, delta)))
      }
      sim.momentum.isTracking = false
      sim.idle(3)
      try #require(sim.controller.loadTap(row)?.end == .older, "the load row is not in the upper half")
    }

    /// One scroll event, with the finger down, that moves the content by `points`.
    func flick(_ points: CGFloat) {
      sim.beginSetup("flick")
      sim.momentum.isTracking = true
      sim.step(scroll: points)
      sim.momentum.isTracking = false
      sim.idle(3)
    }

    /// The status bar's tap: the list scrolls to its top with no finger and no momentum.
    func scrollToTop() {
      sim.beginSetup("top")
      _ = sim.controller.scrollViewShouldScrollToTop(sim.collectionView)
      sim.step(scroll: -(sim.collectionView.contentOffset.y + sim.collectionView.adjustedContentInset.top))
      sim.idle(3)
    }
  }

  /// A gap list relaunched at `saved`, every post down to `marker` read but those between `marker` and `lower`.
  private func gapList(
    saved: Event, marker: Event, lower: Event, mutant: HomeTimelineMutant?
  ) throws -> List {
    let upper = ScanRowTests.Window.order(marker)
    let range = try #require(HomeUnreadRange(upper: upper, lower: ScanRowTests.Window.order(lower)))
    return List(
      homeMutant: mutant, saved: HomeSavedPosition(post: saved.id, offset: 0, marker: upper, unreadRange: range))
  }

  /// The posts of the gap list's two pages, newest first.
  private static let newerPage = GapEndTests.page(from: 100_000, GapEndTests.alice, GapEndTests.bob)
  private static let olderPage = GapEndTests.page(from: 50_000, GapEndTests.alice, GapEndTests.bob)

  /// Reads up to the scan row, or to a gap row, from the posts below it, and taps it: the exception keeps the row below,
  /// the reading position is a loaded post, and only the range's lower end moves to it, so every loaded post above it and
  /// the rest of the range stay unread. The `fillReadAsAScroll` mutant moves the upper end, since the post read last is
  /// the one above the row.
  @Test(arguments: [false, true], [nil, HomeTimelineMutant.fillReadAsAScroll])
  func aFillReadsNoPostAboveTheReader(gapRow: Bool, mutant: HomeTimelineMutant?) throws {
    let reader: Reader
    if gapRow {
      let edge = try #require(Self.newerPage.last)
      reader = Reader(try gapList(saved: Self.olderPage[3], marker: edge, lower: Self.olderPage[3], mutant: mutant))
    } else {
      reader = Reader(ScanRowTests.Window(span: 250, saved: 3, homeMutant: mutant))
    }
    defer { reader.sim.tearDown() }
    let source = reader.source
    let heard = Heard(source)
    try reader.readToTheRow()
    let before = try #require(source.unread.range, "the reader left no unread range")
    let neighbour = try reader.neighbour()
    try #require(source.order(neighbour) == before.lower, "the row below is not the range's lower end")
    let count = source.keptUnread

    reader.tap()

    #expect(heard.fills.count == 1 && heard.fills.first?.exception == true, "the exception did not run")
    let top = try #require(reader.top)
    let read = try #require(source.order(top), "the reading position is no post")
    try #require(before.contains(read), "the reading position is no loaded post")
    if mutant != nil {
      #expect(source.unread.range == HomeUnreadRange(upper: read, lower: before.lower), "the mutant kept the range")
      return
    }
    #expect(source.unread.range == HomeUnreadRange(upper: before.upper, lower: read))
    let below = source.rows.compactMap { source.order($0.id) }.filter { !($0 < read) && $0 < before.lower }
    let brought = gapRow ? Gap.olderPosts.count : 0
    #expect(source.keptUnread == count + brought - below.count, "\(count) before, \(below.count) read")
    #expect(source.savedPosition?.post == read.id)
    #expect(source.savedPosition?.unreadRange == source.unread.range)
    #expect(reader.sim.violations.isEmpty, "\(reader.sim.violations.prefix(3))")
  }

  /// Brings a reader above the load row with never-shown posts below it, as `way` does.
  private func arrive(_ way: WayIn, mutant: HomeTimelineMutant?) throws -> Reader {
    if way == .gapRow {
      let saved = Self.newerPage[30]
      let list = try gapList(saved: saved, marker: saved, lower: Self.olderPage[10], mutant: mutant)
      let reader = Reader(list)
      try reader.readToTheRow()
      return reader
    }
    let window = ScanRowTests.Window(span: 250, saved: 3, homeMutant: mutant)
    let reader = Reader(window)
    switch way {
    case .secondTap:
      try reader.readToTheRow()
      // A finger on the list in the tap's frame ends its token: the posts land below the row.
      _ = window.tap(reader.row, touching: true)
    case .statusBar:
      try reader.readToTheRow()
      reader.tap()
      try #require(window.sim.exceptionHolds == 1, "the first tap took no exception")
      reader.scrollToTop()
      try reader.readToTheRow()
    case .flick, .gapRow:
      let row = try #require(window.sim.offset(of: reader.row))
      reader.flick(row - 1.5 * reader.visibleHeight)
      try reader.readToTheRow()
    }
    return reader
  }

  /// With never-shown posts below the row and above the reader, the exception does not run: the post at the top stays
  /// within 1 pt, the posts land below the row, both ends of the range stay, and the source hears why. The
  /// `exceptionWithUnreadOnBothSides` mutant runs it anyway: the post at the top moves and an end moves over posts that
  /// were never shown.
  @Test(arguments: WayIn.allCases, [nil, HomeTimelineMutant.exceptionWithUnreadOnBothSides])
  func unreadPostsOnBothSidesLeaveTheFillToTheUsualRule(way: WayIn, mutant: HomeTimelineMutant?) throws {
    let reader = try arrive(way, mutant: mutant)
    defer { reader.sim.tearDown() }
    let source = reader.source
    let heard = Heard(source)
    let range = try #require(source.unread.range, "\(way) left no unread range")
    let neighbour = try reader.neighbour()
    let kept = try #require(source.order(neighbour))
    try #require(range.contains(kept), "the row below is not strictly inside the range")
    let count = source.keptUnread
    let top = try #require(reader.top)
    try #require(source.order(top) != nil, "no post holds the top")
    let topBefore = try #require(reader.sim.offset(of: top))
    let neighbourBefore = try #require(reader.sim.offset(of: neighbour))

    reader.tap()

    let topMoved = try #require(reader.sim.offset(of: top)) - topBefore
    if mutant != nil {
      #expect(
        heard.fills.last?.exception == true && topMoved < -ContainerSimulation.threshold, "the mutant kept \(top)")
      #expect(source.unread.range != range, "the mutant read no unseen post")
      return
    }
    #expect(heard.ends.isEmpty, "the token ended by \(heard.ends)")
    #expect(heard.fills.map(\.usual) == [.unreadOnBothSides])
    #expect(heard.fills.last?.kept == top)
    #expect(abs(topMoved) <= ContainerSimulation.threshold, "\(top.rawValue) moved \(topMoved) pt")
    let neighbourMoved = try #require(reader.sim.offset(of: neighbour)) - neighbourBefore
    #expect(neighbourMoved > ContainerSimulation.threshold, "the posts did not land below the row")
    #expect(source.unread.range == range)
    #expect(source.keptUnread == count + (way == .gapRow ? Gap.olderPosts.count : 0))
    #expect(reader.sim.violations.isEmpty, "\(reader.sim.violations.prefix(3))")
  }

  /// Scrolling to the scan row from below, or past it and back down, shows every post on the way: the row below is the
  /// range's lower end and the exception runs. The `noExceptionWithARange` mutant never runs it while a range exists.
  @Test(arguments: [false, true], [nil, HomeTimelineMutant.noExceptionWithARange])
  func scrollingToTheRowKeepsTheException(andBack: Bool, mutant: HomeTimelineMutant?) throws {
    let reader = Reader(ScanRowTests.Window(span: 250, saved: 3, homeMutant: mutant))
    defer { reader.sim.tearDown() }
    let heard = Heard(reader.source)
    try reader.readToTheRow()
    if andBack {
      reader.sim.beginSetup("up")
      reader.sim.momentum.isTracking = true
      reader.sim.idle(1)
      for _ in 0..<40 { reader.sim.step(scroll: -20) }
      reader.sim.momentum.isTracking = false
      reader.sim.idle(2)
      try reader.readToTheRow()
    }
    let neighbour = try reader.neighbour()
    try #require(reader.source.unread.range?.lower == reader.source.order(neighbour), "the page is not connected")
    let before = try #require(reader.sim.offset(of: neighbour))

    reader.tap()

    if mutant != nil {
      #expect(heard.fills.map(\.usual) == [.unreadOnBothSides], "the mutant took the exception")
      return
    }
    #expect(heard.fills.count == 1 && heard.fills.first?.exception == true && heard.fills.first?.kept == neighbour)
    let moved = try #require(reader.sim.offset(of: neighbour)) - before
    #expect(abs(moved) <= ContainerSimulation.threshold, "\(neighbour.rawValue) moved \(moved) pt")
    #expect(reader.sim.violations.isEmpty, "\(reader.sim.violations.prefix(3))")
  }

  /// The scan row itself at the top of the list, reached from the post above it, with its token ended by a touch: the
  /// usual older-end rule keeps the row below it, which is the unread range's lower end, and a loaded post takes the top.
  /// That is no scroll either: the lower end moves to it and the upper end stays. The `keptRowOnlyByException` mutant
  /// names the kept row for the exception only, so the upper end moves over posts that were never shown.
  @Test(arguments: [nil, CollectionTimelineMutant.keptRowOnlyByException])
  func aFillUnderTheUsualRuleReadsNoPostAboveTheReader(mutant: CollectionTimelineMutant?) throws {
    let window = ScanRowTests.Window(span: 250, saved: 3, mutant: mutant)
    let reader = Reader(window)
    defer { reader.sim.tearDown() }
    let source = reader.source
    let heard = Heard(source)
    try reader.readToTheRow()
    // Down until the row holds the top, as high on screen as that allows, so that a loaded post holds the top after the
    // fill instead of the row below.
    for offset in stride(from: CGFloat(80), through: 0, by: -10) where window.anchor != reader.row {
      try window.place(reader.row, at: offset)
    }
    try #require(window.anchor == reader.row, "the scan row does not hold the top")
    let before = try #require(source.unread.range, "the reader left no unread range")
    let neighbour = try reader.neighbour()
    try #require(source.order(neighbour) == before.lower, "the row below is not the range's lower end")
    try #require(source.unread.lastRead.map { $0 < before.lower } == true, "the reader did not come from above")
    let neighbourBefore = try #require(reader.sim.offset(of: neighbour))
    let count = source.keptUnread

    #expect(window.tap(reader.row, touching: true) == .older)

    #expect(heard.ends == [.touch] && heard.fills.isEmpty, "the touch did not end the tap's token")
    let moved = try #require(reader.sim.offset(of: neighbour)) - neighbourBefore
    #expect(abs(moved) <= ContainerSimulation.threshold, "\(neighbour.rawValue) moved \(moved) pt")
    let top = try #require(reader.top)
    let read = try #require(source.order(top), "the reading position is no post")
    try #require(before.contains(read), "the reading position is no loaded post")
    if mutant != nil {
      #expect(source.unread.range == HomeUnreadRange(upper: read, lower: before.lower), "the mutant kept the range")
      return
    }
    #expect(source.unread.range == HomeUnreadRange(upper: before.upper, lower: read))
    let below = source.rows.compactMap { source.order($0.id) }.filter { !($0 < read) && $0 < before.lower }
    #expect(source.keptUnread == count - below.count, "\(count) before, \(below.count) read")
    #expect(reader.sim.violations.isEmpty, "\(reader.sim.violations.prefix(3))")
  }

  /// The pill's tap reads every post: with the scan row placed again by a jump, as the home replay does, no unread
  /// range is left and the exception runs. Without the tap the unread posts on both sides leave the fill to the usual
  /// rule.
  @Test(arguments: [false, true])
  func afterThePillsTapTheExceptionRuns(tapped: Bool) throws {
    let reader = try arrive(.flick, mutant: nil)
    defer { reader.sim.tearDown() }
    let source = reader.source
    let heard = Heard(source)
    try #require(source.unread.range != nil, "the reader left no unread range")
    reader.sim.beginSetup("place")
    if tapped {
      reader.sim.step(userAction: true) { reader.sim.controller.unreadPillTapped() }
      reader.sim.idle(3)
      try #require(source.unread.range == nil && source.unreadCount == 0, "the pill's tap left unread posts")
    }
    let anchor = TimelineAnchor(rowID: reader.row, offset: reader.visibleHeight * 0.3)
    source.requestRestore(anchor, holdsPosition: false)
    reader.sim.controller.applyPendingRestore()
    reader.sim.idle(3)
    try #require(reader.sim.controller.loadTap(reader.row)?.end == .older, "the row is not in the upper half")
    #expect((source.unread.range == nil) == tapped, "the placement changed whether a range is left")
    let neighbour = try reader.neighbour()
    #expect(source.unreadOnBothSides(keeping: neighbour) == !tapped)
    let before = try #require(reader.sim.offset(of: neighbour))

    reader.tap()

    let usual: TapTokenUsual? = tapped ? nil : .unreadOnBothSides
    #expect(heard.fills.map(\.usual) == [usual])
    let moved = try #require(reader.sim.offset(of: neighbour)) - before
    #expect((abs(moved) <= ContainerSimulation.threshold) == tapped, "\(neighbour.rawValue) moved \(moved) pt")
    #expect(reader.sim.violations.isEmpty, "\(reader.sim.violations.prefix(3))")
  }
}

extension HomeTimelineSource {
  /// Every post kept unread, the unread range's included wherever the reader is: the pill leaves the range out once it
  /// lies below the reader.
  fileprivate var keptUnread: Int { unread.unreadCount + spanUnreadCount + unread.rangeCount }
}
