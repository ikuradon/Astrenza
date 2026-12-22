import Foundation
import HomeTimeline
import NostrKit
import Testing
import TimelineRows

@testable import TimelineSources

// Gaps that take the place of more than the tapped row, or are reported while a momentum holds the fill.
extension HomeWaitingFillTests {
  /// One gap the sync reports in place of two shown rows, the tapped one, whose older-end load waits for its tick, and
  /// another above it: the row for it lands with the load's posts, and both rows leave in that batch. The
  /// `waitingFillsGapsLate` mutant replaces the other row, off screen, at once.
  @Test(arguments: [nil, HomeTimelineMutant.waitingFillsGapsLate])
  func aGapThatReplacesAnotherRowTooLandsWithTheWaitingLoadsPosts(mutant: HomeTimelineMutant?) throws {
    let author = Fix.key(1)
    let source = HomeTimelineSource(authors: [author], mutant: mutant)
    var batches: [TimelineApplyBatch] = []
    source.addApplyObserver { batches.append($0) }
    source.gapLoadRequested = { _, _, _ in }
    let tapped: ClosedRange<Int64> = 1_001...19_600
    let other: ClosedRange<Int64> = 25_000...30_000
    source.showGaps([tapped, other])
    let posts = [31_000, 24_000, 1_000].flatMap { newest in
      (0..<20).map { Fix.event(author, newest - 10 * Int64($0)) }
    }
    source.start(posts, cut: false)
    source.tick(now: 1)
    let hold = FakeHold()
    hold.onScreen = mutant == nil
    source.growthHold = hold
    let id = HomeGap.rowID(lowerBound: tapped.lowerBound)
    let otherID = HomeGap.rowID(lowerBound: other.lowerBound)
    source.loadRowTapped(Token.tap(id, .older, token: 1))
    source.loadGap(id, end: .older)
    let post = Fix.event(author, 2_000)
    source.receive([post])
    source.tick(now: 2)
    let left: ClosedRange<Int64> = 4_602...30_000
    source.gapLoadEnded(id, failure: nil, gaps: [left])
    let applied = batches.count
    source.tick(now: 3)
    let early = source.index(of: HomeGap.rowID(lowerBound: left.lowerBound)) != nil
    guard mutant == nil else {
      #expect(early && source.index(of: otherID) == nil, "the mutant kept the gap for the fill")
      return
    }
    #expect(!early, "the gap's row came before the fill")
    #expect(source.index(of: id) != nil && source.index(of: otherID) != nil, "a row left before the fill")
    source.tick(now: 4)
    source.tick(now: 5)
    let changed = batches.dropFirst(applied).filter { !$0.insertedIDs.isEmpty || !$0.removedIDs.isEmpty }
    #expect(changed.count == 1)
    let fill = try #require(changed.first)
    #expect(fill.tapToken == 1)
    #expect(Set(fill.removedIDs) == [id, otherID] && Set(fill.filledGaps).isSuperset(of: [id, otherID]))
    #expect(Set(fill.insertedIDs) == [HomeGap.rowID(lowerBound: left.lowerBound), HomeTimelineSource.rowID(post.id)])
    #expect(source.changes.waitingLate.isEmpty)
  }

  /// The same for a scan read: a gap reported after its answer takes the place of a row in the top stretch and sorts among
  /// the read's posts. Its row lands with them and the other row leaves in that batch, with a live token, whose fill waits
  /// for a tick of its own, and with none.
  @Test(arguments: [false, true])
  func aGapThatReplacesAnotherRowLandsWithAScanReadsPosts(token: Bool) throws {
    let source = try notes.open(
      saved: HomeSavedPosition(post: all[850].id, offset: 0, marker: HomeWindowWorld.order(all[850])))
    let shown: ClosedRange<Int64> = 850...860
    source.showGaps([shown])
    source.tick(now: 2)
    source.tick(now: 3)
    let shownID = HomeGap.rowID(lowerBound: shown.lowerBound)
    try #require(source.index(of: shownID) != nil, "the first gap shows no row")
    let hold = FakeHold()
    hold.onScreen = true
    source.growthHold = hold
    var batches: [TimelineApplyBatch] = []
    source.addApplyObserver { batches.append($0) }
    source.loadRowTapped(Token.tap(Self.scan, .older, token: token ? 1 : nil))
    source.loadGap(Self.scan, end: .older)
    source.showGaps([605...860])
    for now in 4...6 { source.tick(now: Double(now)) }
    let gap = HomeGap.rowID(lowerBound: 605)
    let changed = batches.filter { !$0.insertedIDs.isEmpty || !$0.removedIDs.isEmpty }
    #expect(changed.count == 1)
    let fill = try #require(changed.first)
    #expect(fill.tapToken == (token ? 1 : nil))
    #expect(fill.insertedIDs.count == 101 && fill.insertedIDs.contains(gap) && fill.removedIDs == [shownID])
    #expect(Set(fill.filledGaps) == [Self.scan, gap, shownID])
    #expect(source.changes.waitingLate.isEmpty)
    #expect(try notes.windowProblems(source).isEmpty)
  }

  /// A gap among a scan read's posts, first reported while a momentum holds them: its row lands in the batch that lands
  /// the posts, though its place is on screen, named as filled, with a live token or none. The `waitingFillsGapsLate`
  /// mutant leaves it waiting.
  @Test(arguments: [false, true], [nil, HomeTimelineMutant.waitingFillsGapsLate])
  func aGapReportedWhileAMomentumHoldsAScansPostsLandsWithThem(token: Bool, mutant: HomeTimelineMutant?) throws {
    let source = try notes.open(
      saved: HomeSavedPosition(post: all[850].id, offset: 0, marker: HomeWindowWorld.order(all[850])), mutant: mutant)
    let hold = FakeHold()
    hold.onScreen = true
    source.growthHold = hold
    var batches: [TimelineApplyBatch] = []
    source.addApplyObserver { batches.append($0) }
    source.loadRowTapped(Token.tap(Self.scan, .older, token: token ? 1 : nil))
    source.loadGap(Self.scan, end: .older)
    if token { source.tick(now: 2) }
    hold.decelerating = true
    source.tick(now: 3)
    #expect(source.tapTokens.fill == nil && source.changes.holdsStructure)
    source.showGaps([605...610])
    source.tick(now: 4)
    hold.decelerating = false
    source.tick(now: 5)
    source.tick(now: 6)
    let gap = HomeGap.rowID(lowerBound: 605)
    let fill = try #require(batches.first { $0.filledGaps.contains(Self.scan) })
    guard mutant == nil else {
      #expect(!fill.insertedIDs.contains(gap) && !source.changes.waitingLate.isEmpty, "the mutant kept the gap")
      return
    }
    #expect(fill.insertedIDs.count == 101 && fill.insertedIDs.contains(gap))
    #expect(fill.end(of: gap) == .older)
    #expect(source.changes.waitingLate.isEmpty)
    #expect(try notes.windowProblems(source).isEmpty)
  }
}
