import Foundation
import HomeTimeline
import NostrKit
import Testing
import TimelineRows

@testable import TimelineSources

/// The time between the tick that takes the fill of a live tap token and the tick that applies it alone (decision 0002,
/// "Gap load, Anchoring"): what the fill brings shows with its posts and not before, also when a momentum starts in
/// between; a fill waits at most one tick, whatever other fill ends beside it; and the token's life ends with its fill.
@MainActor
struct HomeWaitingFillTests {
  typealias Fix = HomeFixtures
  typealias Token = HomeTapTokenTests
  typealias World = HomeScanGapRowTests.World
  static let scan = HomeTimelineSource.scanRowID
  let notes = HomeWindowWorld()
  let all: [Event]

  init() {
    all = notes.notes(1...900)
  }

  // MARK: Two fills

  /// A fill waits for its tick while the user taps another load row, whose fill is ready in the next tick: the first,
  /// whose token the second tap ended, applies there under the usual rule, and the second still gets a tick of its own
  /// right after. The `givenBackWaivesEveryFill` mutant applies both together.
  @Test(arguments: [false, true], [nil, HomeTimelineMutant.givenBackWaivesEveryFill])
  func aFillGivenBackCostsTheNextTapsFillNoTickOfItsOwn(scanFirst: Bool, mutant: HomeTimelineMutant?) throws {
    let world = World(span: 120, gapLower: 17_050, mutant: mutant)
    let hold = FakeHold()
    hold.onScreen = true
    world.source.growthHold = hold
    world.source.gapLoadRequested = { _, _, _ in }
    let gap = try world.gapRow()
    let rows = scanFirst ? [Self.scan, gap] : [gap, Self.scan]
    func tap(_ row: TimelineRowID, token: Int) {
      world.source.loadRowTapped(Token.tap(row, .older, token: token))
      world.source.loadGap(row, end: .older)
      if row == gap { world.source.gapLoadEnded(gap, failure: nil, gaps: []) }
    }
    tap(rows[0], token: 1)
    world.source.tick(now: 2)
    #expect(world.source.tapTokens.fill?.token == 1)
    world.source.tapTokenEnded(1, reason: .otherTap)
    tap(rows[1], token: 2)
    let applied = world.batches.count
    world.source.tick(now: 3)
    let first = try #require(world.batches.dropFirst(applied).first)
    #expect(first.tapToken == nil && first.filledGaps.contains(rows[0]))
    if mutant != nil {
      #expect(first.filledGaps.contains(rows[1]), "the mutant let the second fill wait")
      return
    }
    #expect(!first.filledGaps.contains(rows[1]), "the second fill applied with the first")
    world.source.tick(now: 4)
    #expect(world.batches.count == applied + 2)
    let second = try #require(world.batches.last)
    #expect(second.tapToken == 2 && second.tapTokenRow == rows[1])
    #expect(second.filledGaps.contains(rows[1]) && !second.filledGaps.contains(rows[0]))
    #expect(world.isInOrder())
  }

  // MARK: The scan row and the badge

  /// A source on the 900 notes, the saved post and the marker at note 50: the newest page 900...801, the span 800...551,
  /// the lower stretch below, every note above 50 unread. `loads` counts the scan reads asked for.
  private func open(_ mutant: HomeTimelineMutant? = nil) throws -> (HomeTimelineSource, Recorder) {
    let saved = all[850]
    let source = try notes.open(
      saved: HomeSavedPosition(post: saved.id, offset: 0, marker: HomeWindowWorld.order(saved)), mutant: mutant)
    let recorder = Recorder()
    source.growthHold = recorder.hold
    let answer = source.scanLoadRequested
    source.scanLoadRequested = {
      recorder.loads += 1
      answer?($0)
    }
    source.addApplyObserver { [weak source] batch in
      recorder.batches.append(batch)
      if let source { recorder.counts.append(source.unreadCount) }
    }
    return (source, recorder)
  }

  private func tapScan(_ source: HomeTimelineSource, token: Int) {
    source.loadRowTapped(Token.tap(Self.scan, .older, token: token))
    source.loadGap(Self.scan, end: .older)
  }

  private func scan(_ source: HomeTimelineSource) -> HomeScan? {
    guard case .homeScan(let scan) = source.row(Self.scan)?.content else { return nil }
    return scan
  }

  /// While the fill waits for its tick, the badge keeps its count and the scan row its count and its loading state, and a
  /// second tap loads nothing; the counts change in the batch that lands the posts. The same when a momentum starts
  /// before that tick: the fill waits for its end. The `waitingScanShowsItsCounts` mutant shows the read's counts early.
  @Test(arguments: [false, true], [nil, HomeTimelineMutant.waitingScanShowsItsCounts])
  func theCountsChangeWithThePostsOfTheFill(momentum: Bool, mutant: HomeTimelineMutant?) throws {
    let (source, recorder) = try open(mutant)
    #expect(source.unreadCount == 850)
    #expect(scan(source) == HomeScan(count: 250))
    tapScan(source, token: 1)
    source.tick(now: 2)
    if mutant != nil {
      #expect(source.unreadCount == 750 && scan(source)?.load == .idle, "the mutant kept the counts")
      return
    }
    func expectWaiting() {
      #expect(source.unreadCount == 850)
      #expect(scan(source) == HomeScan(count: 250, load: .loading))
      source.loadGap(Self.scan, end: .older)
      #expect(recorder.loads == 1, "a second tap started a load")
    }
    expectWaiting()
    var now = 3.0
    if momentum {
      recorder.hold.decelerating = true
      while now < 6 {
        source.tick(now: now)
        expectWaiting()
        now += 1
      }
      recorder.hold.decelerating = false
    }
    let applied = recorder.batches.count
    source.tick(now: now)
    #expect(recorder.batches.count == applied + 1)
    let fill = try #require(recorder.batches.last)
    #expect(fill.filledGaps.contains(Self.scan) && fill.insertedIDs.count == HomeStoreReads.pageLimit)
    #expect(fill.updatedIDs.contains(Self.scan))
    #expect(scan(source) == HomeScan(count: 150))
    #expect(recorder.counts.allSatisfy { $0 == 850 }, "the badge changed with a batch: \(recorder.counts)")
    #expect(source.unreadCount == 850)
    #expect(try notes.windowProblems(source).isEmpty)
  }

  /// The page that empties the span: the scan row stays, loading, until the batch that lands the posts takes it away.
  @Test func theScanRowLeavesWithTheLastPagesPosts() throws {
    let (source, recorder) = try open()
    for token in 1...2 {
      tapScan(source, token: token)
      source.tick(now: Double(token) * 2)
      source.tick(now: Double(token) * 2 + 1)
    }
    #expect(scan(source) == HomeScan(count: 50))
    tapScan(source, token: 3)
    source.tick(now: 6)
    #expect(scan(source) == HomeScan(count: 50, load: .loading))
    #expect(source.unreadCount == 850)
    source.tick(now: 7)
    let fill = try #require(recorder.batches.last)
    #expect(fill.tapToken == 3 && fill.insertedIDs.count == 50 && fill.removedIDs == [Self.scan])
    #expect(source.unreadCount == 850)
    #expect(try notes.windowProblems(source).isEmpty)
  }

  /// A post stored inside the span while the fill waits is counted once its posts landed, never before: a count read
  /// meanwhile answers for the span the read left.
  @Test func aPostStoredInTheSpanMeanwhileCountsAfterTheFill() throws {
    let (source, _) = try open()
    tapScan(source, token: 1)
    source.tick(now: 2)
    let brought = notes.notes(count: 1, at: 700)
    try notes.deliver(brought, to: source)
    #expect(scan(source) == HomeScan(count: 250, load: .loading))
    source.tick(now: 3)
    source.tick(now: 4)
    #expect(scan(source) == HomeScan(count: 151))
    #expect(source.unreadCount == 851)
    #expect(try notes.windowProblems(source).isEmpty)
  }

  /// A read whose token ended before it returned has no tick of its own: its posts land in the next tick, and its counts
  /// show with them, not at the answer.
  @Test func aReadWithoutALiveTokenShowsItsCountsWithItsPosts() throws {
    let (source, recorder) = try open()
    source.loadRowTapped(Token.tap(Self.scan, .older, token: 1))
    source.tapTokenEnded(1, reason: .touch)
    source.loadGap(Self.scan, end: .older)
    #expect(source.scanContent() == HomeScan(count: 250, load: .loading) && source.spanUnreadCount == 250)
    source.tick(now: 2)
    #expect(recorder.batches.last?.filledGaps.contains(Self.scan) == true)
    #expect(scan(source) == HomeScan(count: 150))
    #expect(source.unreadCount == 850)
  }

  // MARK: The token's life

  /// The batch that applies a token's fill ends the token, alone in its tick or, when a momentum held the fill, with the
  /// changes that waited with it: then the batch names the token as shared, for the list to drop it.
  @Test(arguments: [false, true])
  func theFillEndsItsToken(momentum: Bool) throws {
    let (source, recorder) = try open()
    tapScan(source, token: 1)
    source.tick(now: 2)
    #expect(source.isLiveToken(1))
    recorder.hold.decelerating = momentum
    source.tick(now: 3)
    recorder.hold.decelerating = false
    source.tick(now: 4)
    let fill = try #require(recorder.batches.last { $0.filledGaps.contains(Self.scan) })
    #expect(fill.tapToken == (momentum ? nil : 1))
    #expect(fill.sharedTapToken == (momentum ? 1 : nil))
    #expect(source.tapTokens.live == nil)
  }

  // MARK: Gaps reported while a fill waits

  /// An older-end load moved its gap's oldest end; the sync reports the gap left while the load waits for its tick. The
  /// row for it takes the tapped row's place with the posts, though its place is off screen, also when a momentum takes
  /// the fill's tick. The `waitingFillsGapsLate` mutant inserts it a tick before the posts.
  @Test(arguments: [false, true], [nil, HomeTimelineMutant.waitingFillsGapsLate])
  func aGapLeftByAWaitingGapLoadLandsWithItsPosts(beforeItsTick: Bool, mutant: HomeTimelineMutant?) throws {
    let author = Fix.key(1)
    let source = HomeTimelineSource(authors: [author], mutant: mutant)
    let recorder = Recorder()
    source.addApplyObserver { recorder.batches.append($0) }
    source.gapLoadRequested = { _, _, _ in }
    let gap: ClosedRange<Int64> = 10_001...19_600
    source.showGaps([gap])
    source.start(
      (0..<40).map { Fix.event(author, 20_000 - 10 * Int64($0)) }
        + (0..<40).map { Fix.event(author, 10_000 - 10 * Int64($0)) }, cut: false)
    source.tick(now: 1)
    source.growthHold = recorder.hold
    let id = HomeGap.rowID(lowerBound: gap.lowerBound)
    source.loadRowTapped(Token.tap(id, .older, token: 1))
    source.loadGap(id, end: .older)
    let post = Fix.event(author, 12_000)
    source.receive([post])
    source.tick(now: 2)
    let applied = recorder.batches.count
    let left: ClosedRange<Int64> = 13_602...19_600
    source.gapLoadEnded(id, failure: nil, gaps: beforeItsTick ? [gap] : [left])
    source.tick(now: 3)
    source.showGaps([left])
    source.tick(now: 4)
    source.tick(now: 5)
    let leftID = HomeGap.rowID(lowerBound: left.lowerBound)
    let brought = recorder.batches.dropFirst(applied).filter { !$0.insertedIDs.isEmpty }
    let first = try #require(brought.first)
    if mutant != nil, !beforeItsTick {
      #expect(first.insertedIDs == [leftID] && first.tapToken == nil, "the mutant kept the gap for the fill")
      return
    }
    #expect(brought.count == 1)
    #expect(first.tapToken == 1 && first.removedIDs == [id])
    #expect(Set(first.insertedIDs) == [leftID, HomeTimelineSource.rowID(post.id)])
    #expect(source.changes.waitingLate.isEmpty)
  }

  /// The sync reports a gap among the posts a scan read brought while they wait for their tick: its row lands with them,
  /// named as filled, not a tick before. The `waitingFillsGapsLate` mutant inserts it alone.
  @Test(arguments: [false, true], [nil, HomeTimelineMutant.waitingFillsGapsLate])
  func aGapReportedAmongAWaitingScansPostsLandsWithThem(momentum: Bool, mutant: HomeTimelineMutant?) throws {
    let (source, recorder) = try open(mutant)
    tapScan(source, token: 1)
    // The read answered (600...551 and up to 650); the gap is reported before the tick that takes its fill.
    source.showGaps([605...610])
    let applied = recorder.batches.count
    source.tick(now: 2)
    source.tick(now: 3)
    let id = HomeGap.rowID(lowerBound: 605)
    let first = try #require(recorder.batches.dropFirst(applied).first { !$0.insertedIDs.isEmpty })
    if mutant != nil {
      #expect(first.insertedIDs == [id], "the mutant kept the gap for the fill")
      return
    }
    #expect(first.tapToken == 1 && first.insertedIDs.contains(id) && first.insertedIDs.count == 101)
    #expect(first.end(of: id) == .older)
    #expect(source.span.exposedGaps.isEmpty)
    // The next page's fill is in its tick's hand when the gap is reported: a momentum takes that tick or not.
    tapScan(source, token: 2)
    source.tick(now: 4)
    source.showGaps([605...610, 705...710])
    recorder.hold.decelerating = momentum
    source.tick(now: 5)
    recorder.hold.decelerating = false
    source.tick(now: 6)
    source.tick(now: 7)
    let next = HomeGap.rowID(lowerBound: 705)
    let batch = try #require(recorder.batches.first { $0.insertedIDs.contains(next) })
    #expect(batch.filledGaps.contains(Self.scan) && batch.insertedIDs.count == 101)
    #expect(source.span.exposedGaps.isEmpty && source.changes.waitingLate.isEmpty)
    #expect(try notes.windowProblems(source).isEmpty)
  }
}

/// The batches a source applied, with the unread count after each, the scan reads it asked for, and the list's hold.
@MainActor
private final class Recorder {
  var batches: [TimelineApplyBatch] = []
  var counts: [Int] = []
  var loads = 0
  let hold = FakeHold()
}
