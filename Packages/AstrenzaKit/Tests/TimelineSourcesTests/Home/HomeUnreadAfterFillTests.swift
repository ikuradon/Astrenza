import Foundation
import HomeTimeline
import NostrKit
import StoreCore
import Testing
import TimelineRows

@testable import TimelineSources

/// The unread range after an older-end fill whose posts landed above the row the list kept (decision 0002, "Unread
/// badge" and "Gap load, Anchoring"). The posts moved, not the reader: a reader whose page is connected to the range from
/// below moves its lower end, whichever post was read last, and with unread posts on both sides the upper-half exception
/// does not run and neither end moves.
///
/// Every test opens one store of 900 notes, ten seconds apart (note `n` at second `10 n`), so a gap load's posts land
/// between two notes: the newest page 900...801, the span 800...551 (250 posts), the lower stretch 550...1. The tests
/// play the list: they ask `unreadOnBothSides(keeping:)` and report the reading position after the fill.
@MainActor
struct HomeUnreadAfterFillTests {
  typealias Token = HomeTapTokenTests
  static let scan = HomeTimelineSource.scanRowID
  let world = HomeWindowWorld()
  let all: [Event]
  var time = 1.0
  var tokens = 0

  init() {
    all = world.notes((1...900).map { $0 * 10 })
  }

  func row(_ note: Int) -> TimelineRowID { HomeTimelineSource.rowID(all[900 - note].id) }
  func order(_ note: Int) -> HomeOrder { HomeWindowWorld.order(all[900 - note]) }
  func range(_ upper: Int, _ lower: Int) -> HomeUnreadRange? {
    HomeUnreadRange(upper: order(upper), lower: order(lower))
  }

  func open(at note: Int, marker: Int, range: HomeUnreadRange? = nil, mutant: HomeTimelineMutant? = nil) throws
    -> HomeTimelineSource
  {
    try world.open(
      saved: HomeSavedPosition(post: all[900 - note].id, offset: 0, marker: order(marker), unreadRange: range),
      mutant: mutant)
  }

  mutating func tick(_ source: HomeTimelineSource) {
    time += 1
    source.tick(now: time)
  }

  /// The reader scrolls `id` to the top of the list.
  mutating func read(_ id: TimelineRowID, _ source: HomeTimelineSource) {
    source.reportReadingAnchor(TimelineAnchor(rowID: id, offset: 0), afterFillKeeping: nil)
    tick(source)
  }

  mutating func read(_ notes: some Sequence<Int>, _ source: HomeTimelineSource) {
    for note in notes { read(row(note), source) }
  }

  /// The reader taps the scan row in the upper half, and the fill applies alone under the tap's token; with `ended`, the
  /// token ended before.
  mutating func tapScan(_ source: HomeTimelineSource, ended: Bool = false) {
    tokens += 1
    source.loadRowTapped(Token.tap(Self.scan, .older, token: tokens))
    source.loadGap(Self.scan, end: .older)
    if ended { source.tapTokenEnded(tokens, reason: .touch) }
    tick(source)
    tick(source)
  }

  /// The list kept `kept` in place and `id` is the reading position the fill made.
  mutating func report(_ id: TimelineRowID, keeping kept: TimelineRowID, _ source: HomeTimelineSource) {
    source.reportReadingAnchor(TimelineAnchor(rowID: id, offset: 0), afterFillKeeping: kept)
    tick(source)
  }

  /// The reader reads up through the lower stretch, past the scan row to the post above it.
  mutating func readUpPastTheScanRow(mutant: HomeTimelineMutant? = nil) throws -> HomeTimelineSource {
    let source = try open(at: 50, marker: 50, mutant: mutant)
    read(50...550, source)
    read(Self.scan, source)
    read(row(801), source)
    #expect(source.unread.range == range(801, 550))
    #expect(source.unreadCount == 99 + 250)
    return source
  }

  // MARK: Connected from below: the scan row

  /// The exception puts the reader among the posts it loaded: those below the new reading position are read, every post
  /// above it stays unread, also after reading further up and after a relaunch on the saved state. The
  /// `fillReadAsAScroll` mutant moves the upper end instead.
  @Test(arguments: [nil, HomeTimelineMutant.fillReadAsAScroll])
  mutating func aReaderWhoCameFromBelowKeepsThePostsAboveUnread(mutant: HomeTimelineMutant?) throws {
    let source = try readUpPastTheScanRow(mutant: mutant)
    tapScan(source)
    #expect(!source.unreadOnBothSides(keeping: row(550)))
    #expect(source.unreadCount == 99 + 250, "the fill read posts")
    report(row(555), keeping: row(550), source)
    if mutant != nil {
      #expect(source.unreadCount == 99 + 4, "the mutant kept the range above the reader")
      return
    }
    #expect(source.unread.range == range(801, 555))
    #expect(source.unreadCount == 99 + 245)
    read(556...650, source)
    #expect(source.unreadCount == 99 + 150)
    let position = try #require(source.savedPosition)
    #expect(position.post == all[900 - 650].id)
    #expect(position.unreadRange == range(801, 650))
    let relaunched = try world.open(saved: position)
    read(row(650), relaunched)
    #expect(relaunched.unreadCount == 99 + 150)
    read(row(651), relaunched)
    #expect(relaunched.unread.range == range(801, 651))
    #expect(relaunched.unreadCount == 99 + 149)
    #expect(try world.windowProblems(source).isEmpty)
  }

  /// A reader who read down from above to the scan row, through a page of the span: the posts the older end lands above
  /// the kept row are read from the lower end, and what they left unread above stays.
  @Test(arguments: [nil, HomeTimelineMutant.fillReadAsAScroll])
  mutating func aReaderWhoCameFromAboveMovesTheLowerEnd(mutant: HomeTimelineMutant?) throws {
    let source = try readUpPastTheScanRow(mutant: mutant)
    source.loadGap(Self.scan, end: .newer)
    tick(source)
    read((701...800).reversed(), source)
    #expect(source.unread.range == range(701, 550))
    tapScan(source)
    #expect(!source.unreadOnBothSides(keeping: row(550)))
    report(row(555), keeping: row(550), source)
    if mutant != nil {
      #expect(source.unread.range == range(555, 550), "the mutant kept the range above the reader")
      return
    }
    #expect(source.unread.range == range(701, 555))
    #expect(source.unreadCount == 99 + 145)
    #expect(try world.windowProblems(source).isEmpty)
  }

  /// A second tap after reading up through the page the first one loaded, and back down to the row from the post above.
  @Test mutating func aSecondTapAfterReadingUpMovesTheLowerEndAgain() throws {
    let source = try readUpPastTheScanRow()
    tapScan(source)
    report(row(555), keeping: row(550), source)
    read(556...650, source)
    read(Self.scan, source)
    read(row(801), source)
    #expect(source.unread.range == range(801, 650))
    tapScan(source)
    #expect(!source.unreadOnBothSides(keeping: row(650)))
    report(row(655), keeping: row(650), source)
    #expect(source.unread.range == range(801, 655))
    #expect(source.unreadCount == 99 + 145)
    #expect(try world.windowProblems(source).isEmpty)
  }

  /// The scan row itself at the top and no range yet: the read marker moves up to the new reading position, and no
  /// range begins.
  @Test mutating func withoutARangeTheMarkerFollowsTheFill() throws {
    let source = try open(at: 50, marker: 50)
    read(50...550, source)
    read(Self.scan, source)
    #expect(source.unread.range == nil)
    tapScan(source)
    #expect(!source.unreadOnBothSides(keeping: row(550)))
    report(row(555), keeping: row(550), source)
    #expect(source.unread.range == nil)
    #expect(source.unread.marker == order(555))
    #expect(source.unreadCount == 345)
    #expect(try world.windowProblems(source).isEmpty)
  }

  /// A fill after which the reading position is no post moves no end and leaves no side behind: the next post the reader
  /// scrolls down to moves the upper end.
  @Test mutating func aReportOfARowThatIsNoPostLeavesNoSideBehind() throws {
    let source = try readUpPastTheScanRow()
    tapScan(source)
    report(Self.scan, keeping: row(550), source)
    #expect(source.unread.range == range(801, 550))
    read(row(650), source)
    #expect(source.unread.range == range(650, 550))
  }

  /// Until the user acts on a fallback restore, a report after a fill moves neither end nor the saved position.
  @Test mutating func aFillUnderAHeldFallbackMovesNoEnd() throws {
    world.insert([world.deletion(of: [all[900 - 801]], at: 10_000)])
    let source = try open(at: 801, marker: 801, range: range(801, 550))
    let saved = try #require(source.heldPosition)
    report(row(600), keeping: row(550), source)
    #expect(source.unread.range == range(801, 550))
    #expect(source.savedPosition == saved)
  }

  // MARK: Unread posts on both sides

  /// A second tap while the posts of a fill that landed below the row (its token had ended) are unread: they lie below
  /// the kept row and the rest of the span above it. The kept place is inside the range, so the list keeps the usual
  /// rule, and both ends stay. The `exceptionWithUnreadOnBothSides` mutant answers no.
  @Test(arguments: [nil, HomeTimelineMutant.exceptionWithUnreadOnBothSides])
  mutating func unreadPostsBelowTheRowAreUnreadOnBothSides(mutant: HomeTimelineMutant?) throws {
    let source = try readUpPastTheScanRow(mutant: mutant)
    tapScan(source, ended: true)
    #expect(source.unread.range.map { $0.contains(order(650)) } == true)
    tapScan(source)
    #expect(source.unreadOnBothSides(keeping: row(650)) == (mutant == nil))
    guard mutant == nil else { return }
    read(row(801), source)
    #expect(source.unread.range == range(801, 550))
    #expect(source.unreadCount == 99 + 250)
    #expect(try world.windowProblems(source).isEmpty)
  }

  /// The scan row itself at the top with unread posts on both sides: the usual older-end rule keeps the row below it, the
  /// reader lands inside the range, and neither end moves, also when the same post is reported again.
  @Test mutating func aReaderPlacedInsideTheRangeMovesNeitherEnd() throws {
    let source = try readUpPastTheScanRow()
    tapScan(source, ended: true)
    read(Self.scan, source)
    tapScan(source, ended: true)
    #expect(source.unreadOnBothSides(keeping: row(650)))
    report(row(655), keeping: row(650), source)
    #expect(source.unread.range == range(801, 550))
    read(row(655), source)
    #expect(source.unread.range == range(801, 550))
    #expect(source.unreadCount == 99 + 250)
    #expect(source.savedPosition?.post == all[900 - 655].id)
  }

  /// With the reader's page connected to the range, the exception may run (the `noExceptionWithARange` mutant never lets
  /// it).
  @Test(arguments: [nil, HomeTimelineMutant.noExceptionWithARange])
  mutating func aConnectedPageAllowsTheException(mutant: HomeTimelineMutant?) throws {
    let source = try readUpPastTheScanRow(mutant: mutant)
    tapScan(source)
    #expect(source.unreadOnBothSides(keeping: row(550)) == (mutant != nil))
  }
}
