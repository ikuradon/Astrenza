import Foundation
import HomeTimeline
import NostrKit
import Testing
import TimelineRows

@testable import TimelineSources

// The span as the list shows it while a scan read's posts wait for the batch that lands them (decision 0002, "Unread
// badge"): the reader's place is judged against the row that still stands on screen, not against the read cursors.
extension HomeUnreadAfterFillTests {
  /// What became of the tap token of the scan row's tap.
  enum TokenLife: CaseIterable, Sendable {
    case live
    case endedBeforeTheAnswer
    case endedAfterTheAnswer
    case none
  }

  /// When the reader scrolls to the post above the scan row, between the read's answer and its posts.
  struct Wait: Sendable, CustomTestStringConvertible {
    let life: TokenLife
    let end: HomeLoadEnd
    let momentum: Bool

    /// Only an older end carries a token.
    static let all = [false, true].flatMap { momentum in
      TokenLife.allCases.map { Wait(life: $0, end: .older, momentum: momentum) }
        + [Wait(life: .none, end: .newer, momentum: momentum)]
    }

    var testDescription: String { "\(life), \(end) end, \(momentum ? "under a momentum" : "at rest")" }
  }

  /// The scan row's tap, its read answered, and the reader at the post above the row before the posts land; then they
  /// land.
  private mutating func crossWhileThePageWaits(_ wait: Wait, _ source: HomeTimelineSource) throws {
    let hold = FakeHold()
    source.growthHold = hold
    tokens += 1
    let token = wait.life == .none ? nil : tokens
    source.loadRowTapped(Token.tap(Self.scan, wait.end, token: token))
    if wait.life == .endedBeforeTheAnswer { source.tapTokenEnded(tokens, reason: .touch) }
    let rows = source.rowIDs
    source.loadGap(Self.scan, end: wait.end)
    // The live token's fill waits for a tick of its own; any other lands in the next one, unless a momentum holds it.
    let staged = wait.end == .older && (wait.life == .live || wait.life == .endedAfterTheAnswer)
    if staged { tick(source) }
    if wait.life == .endedAfterTheAnswer { source.tapTokenEnded(tokens, reason: .touch) }
    hold.decelerating = wait.momentum
    if wait.momentum { tick(source) }
    try #require(source.rowIDs == rows, "the page landed before the reader moved")
    source.reportReadingAnchor(TimelineAnchor(rowID: row(801), offset: 0), afterFillKeeping: nil)
    if wait.momentum { tick(source) }
    try #require(source.rowIDs == rows, "the page landed during the momentum")
    hold.decelerating = false
    tick(source)
    tick(source)
    try #require(source.rowIDs != rows, "the page never landed")
  }

  /// The span's last page waits while the reader scrolls past the row to the post above it: the posts the row still hid
  /// are the unread range, and stay unread once they land and after a relaunch. The `readerJudgedByLoadedEdge` mutant
  /// finds no edge there and reads them.
  @Test(arguments: Wait.all, [nil, HomeTimelineMutant.readerJudgedByLoadedEdge])
  mutating func theLastPagesPostsStayUnreadWhenTheReaderPassesTheRowFirst(
    wait: Wait, mutant: HomeTimelineMutant?
  ) throws {
    let source = try open(at: 50, marker: 50, mutant: mutant)
    read(row(550), source)
    for top in [650, 750] {
      tapScan(source)
      read(row(top), source)
    }
    #expect(source.unread.range == nil && source.unread.marker == order(750))
    #expect(source.unreadCount == 100 + 50)
    try crossWhileThePageWaits(wait, source)
    #expect(source.index(of: Self.scan) == nil)
    guard mutant == nil else {
      #expect(source.unread.range == nil && source.unreadCount == 99, "the mutant kept the page unread")
      return
    }
    #expect(source.unread.range == range(801, 750))
    #expect(source.unreadCount == 99 + 50)
    let relaunched = try world.open(saved: source.savedPosition)
    #expect(relaunched.unreadCount == 99 + 50)
    #expect(try world.windowProblems(source).isEmpty)
  }

  /// The same with a page that leaves posts in the span: a newer end's moves the top stretch's edge down (an older end's
  /// leaves it, so the mutant changes nothing there).
  @Test(arguments: Wait.all, [nil, HomeTimelineMutant.readerJudgedByLoadedEdge])
  mutating func aPagesPostsStayUnreadWhenTheReaderPassesTheRowFirst(wait: Wait, mutant: HomeTimelineMutant?) throws {
    let source = try open(at: 50, marker: 50, mutant: mutant)
    read(row(550), source)
    try crossWhileThePageWaits(wait, source)
    #expect(source.index(of: Self.scan) != nil)
    if mutant != nil, wait.end == .newer {
      #expect(source.unread.range == range(701, 550), "the mutant kept the page unread")
      return
    }
    #expect(source.unread.range == range(801, 550))
    #expect(source.unreadCount == 99 + 250)
    let relaunched = try world.open(saved: source.savedPosition)
    #expect(relaunched.unreadCount == 99 + 250)
    #expect(try world.windowProblems(source).isEmpty)
  }

  /// A gap row above the scan row, whose older end lands while the span's last page still waits: the scan row stands
  /// below the gap row and hides the page's posts, so unread posts lie on both sides and the exception does not run. The
  /// page's posts land unread. The `readerJudgedByLoadedEdge` mutant looks through the row and lets the exception run.
  @Test(arguments: [nil, HomeTimelineMutant.readerJudgedByLoadedEdge])
  mutating func aGapRowAboveAScanRowWhosePageWaitsIsUnreadOnBothSides(mutant: HomeTimelineMutant?) throws {
    let source = try readUpPastTheScanRow(mutant: mutant)
    for _ in 0..<2 {
      source.loadGap(Self.scan, end: .newer)
      tick(source)
    }
    read((603...800).reversed(), source)
    #expect(source.unread.range == range(603, 550))
    source.gapLoadRequested = { _, _, _ in }
    source.showGaps([6_010...6_018])
    tick(source)
    let gap = HomeGap.rowID(lowerBound: 6_010)
    let index = try #require(source.index(of: gap))
    try #require(source.rowIDs[(index - 1)...(index + 1)] == [row(601), gap, Self.scan])

    // The scan row's last page is asked for, then the gap row is tapped, whose load ends first.
    let answer = try #require(source.scanLoadRequested)
    var asked: HomeScanRequest?
    source.scanLoadRequested = { asked = $0 }
    source.loadRowTapped(Token.tap(Self.scan, .older, token: 1))
    source.loadGap(Self.scan, end: .older)
    source.tapTokenEnded(1, reason: .otherTap)
    source.loadRowTapped(Token.tap(gap, .older, token: 2))
    source.loadGap(gap, end: .older)
    source.gapLoadEnded(gap, failure: nil, gaps: [6_010...6_012, 6_015...6_018])
    tick(source)
    #expect(source.tapTokens.fill?.token == 2)
    answer(try #require(asked))

    var applied: [TimelineApplyBatch] = []
    source.addApplyObserver { applied.append($0) }
    tick(source)
    #expect(applied.last?.tapToken == 2 && applied.last?.insertedIDs == [HomeGap.rowID(lowerBound: 6_015)])
    #expect(source.index(of: Self.scan) != nil)
    guard mutant == nil else {
      #expect(!source.unreadOnBothSides(keeping: Self.scan), "the mutant judged the row that shows")
      // The list: the second gap row pushes the post right above it to the top.
      report(row(602), keeping: Self.scan, source)
      #expect(source.unread.range == range(603, 602))
      return
    }
    #expect(source.unreadOnBothSides(keeping: Self.scan))
    tick(source)
    #expect(source.index(of: Self.scan) == nil && source.index(of: row(600)) != nil)
    #expect(source.unread.range == range(603, 550))
    #expect(source.unreadCount == 99 + 52)
    #expect(try world.windowProblems(source).isEmpty)
  }
}
