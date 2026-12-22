import Foundation
import HomeTimeline
import NostrKit
import Testing
import TimelineRows

@testable import TimelineSources

// A gap row clipped at the top stretch's lower edge that an older-end scan page moves among its posts: what becomes of it
// when the sync's gaps change between the read's answer and the batch that lands the posts, and what a scroll from it
// reads.
extension HomeUnreadAfterFillTests {
  /// What the list did with the batches that changed rows, and the reading positions it reported.
  @MainActor
  final class PlayedList {
    fileprivate(set) var batches: [TimelineApplyBatch] = []
    fileprivate(set) var reported: [TimelineRowID] = []
    /// Whether the list was refused the exception for the fill.
    fileprivate(set) var refused = false
  }

  /// The batch the page's posts land in.
  enum Landing: CaseIterable, Sendable {
    /// The live token's fill, in a tick of its own.
    case ownTick
    /// The token ended: the next tick, with whatever else arrived.
    case sharedTick
    /// A momentum holds the fill until it ends.
    case momentumEnd
  }

  private static func gap(_ lower: Int64, _ generation: Int = 0) -> TimelineRowID {
    HomeGap.rowID(lowerBound: lower, generation: generation)
  }

  private func gapRows(_ ids: [TimelineRowID]) -> [TimelineRowID] {
    ids.filter { HomeGap.lowerBound(of: $0) != nil }
  }

  /// Plays the list inside each batch, for a layout where note 550 is kept with one post of the page and the lower part
  /// of the row above that post on screen. After the token's fill a gap row right above note 551 is the reading position,
  /// since it is short and most of it shows; a post there shows less than half of itself, so note 551 is. When the row at
  /// the top leaves later, the list keeps the row above it, and note 551 comes to the top with no row kept below a fill.
  /// Any other fill leaves note 801 at the top.
  private func playTheList(_ source: HomeTimelineSource) -> PlayedList {
    let played = PlayedList()
    let kept = row(550)
    let first = row(551)
    source.addApplyObserver { [weak source] batch in
      guard let source, !batch.insertedIDs.isEmpty || !batch.removedIDs.isEmpty else { return }
      played.batches.append(batch)
      if batch.tapToken != nil {
        played.refused = source.unreadOnBothSides(keeping: kept)
        let above = source.index(of: first).flatMap { $0 > 0 ? source.rowIDs[$0 - 1] : nil }
        let gapRow = above.flatMap { HomeGap.lowerBound(of: $0) == nil ? nil : $0 }
        played.reported.append(gapRow ?? first)
        source.reportReadingAnchor(
          TimelineAnchor(rowID: gapRow ?? first, offset: gapRow == nil ? 47 : -5), afterFillKeeping: kept)
      } else if let top = played.reported.last, batch.removedIDs.contains(top) {
        played.reported.append(first)
        source.reportReadingAnchor(TimelineAnchor(rowID: first, offset: -5), afterFillKeeping: nil)
      }
    }
    return played
  }

  /// The reader above the scan row with a gap row between them, its oldest end among the posts of the older end's page.
  /// The scan row is tapped and its read answered, the sync then reports `gaps`, and nothing moved yet: the next tick
  /// lands the page.
  private mutating func answerThenReport(
    _ gaps: [ClosedRange<Int64>], landing: Landing, hold: FakeHold, mutant: HomeTimelineMutant? = nil
  ) throws -> (source: HomeTimelineSource, played: PlayedList) {
    let source = try readUpPastTheScanRow(mutant: mutant)
    source.showGaps([5_520...8_600])
    tick(source)
    let index = try #require(source.index(of: Self.gap(5_520)), "the clipped gap shows no row")
    let around = Array(source.rowIDs[(index - 1)...(index + 2)])
    try #require(around == [row(801), Self.gap(5_520), Self.scan, row(550)])
    hold.onScreen = true
    source.growthHold = hold
    let played = playTheList(source)
    tokens += 1
    source.loadRowTapped(Token.tap(Self.scan, .older, token: tokens))
    source.loadGap(Self.scan, end: .older)
    source.showGaps(gaps)
    let rows = source.rowIDs
    switch landing {
    case .ownTick:
      tick(source)
      try #require(source.tapTokens.fill != nil, "the fill does not wait for a tick of its own")
    case .sharedTick:
      source.tapTokenEnded(tokens, reason: .touch)
    case .momentumEnd:
      hold.decelerating = true
      tick(source)
      tick(source)
      try #require(source.tapTokens.fill == nil && source.changes.holdsStructure, "the momentum holds no fill")
      hold.decelerating = false
    }
    try #require(source.rowIDs == rows, "a row changed before the fill")
    #expect(source.unread.range == range(801, 550))
    #expect(source.keptUnread == 99 + 250)
    return (source, played)
  }

  /// Another gap overlaps the moved row's range: its row lands with the page's posts and the old row leaves in that batch,
  /// for good, so the next tick changes nothing. After the token's fill the reading position is a loaded post connected
  /// from below, and the lower end moves to it. The `replacedGapRowComesBack` mutant shows the old row beside the new one
  /// until it is off screen; at the top after the token's fill, its going leaves the reader as if they had come from above,
  /// and the posts above them count as read.
  @Test(arguments: Landing.allCases, [nil, HomeTimelineMutant.replacedGapRowComesBack])
  mutating func aMovedGapRowReplacedBeforeTheFillDoesNotComeBack(
    landing: Landing, mutant: HomeTimelineMutant?
  ) throws {
    let hold = FakeHold()
    defer { withExtendedLifetime(hold) {} }
    let (source, played) = try answerThenReport([5_540...8_600], landing: landing, hold: hold, mutant: mutant)
    let old = Self.gap(5_520)
    let new = Self.gap(5_540)

    tick(source)
    let fill = try #require(played.batches.first, "the fill did not apply")
    #expect(played.batches.count == 1 && (fill.tapToken != nil) == (landing == .ownTick) && !played.refused)
    #expect(fill.removedIDs == [old])
    #expect(fill.end(of: old) == .older && fill.end(of: new) == .older)
    if mutant != nil {
      #expect(gapRows(source.rowIDs) == [new, Self.gap(5_520, 1)], "the mutant brought no row back")
      hold.onScreen = false
      tick(source)
      #expect(gapRows(source.rowIDs) == [new] && played.batches.count == 2)
      guard landing == .ownTick else { return }
      #expect(source.unread.range == range(551, 550) && source.keptUnread == 99, "the mutant kept the posts unread")
      return
    }
    #expect(gapRows(source.rowIDs) == [new])
    #expect(gapRows(fill.insertedIDs) == [new])
    #expect(Set(fill.filledGaps) == [Self.scan, old, new])

    tick(source)
    #expect(gapRows(source.rowIDs) == [new])
    #expect(played.batches.count == 1)
    #expect(played.reported == (landing == .ownTick ? [row(551)] : []))
    let lower = landing == .ownTick ? 551 : 550
    #expect(source.unread.range == range(801, lower))
    #expect(source.keptUnread == 99 + 800 - lower)
    #expect(source.savedPosition?.unreadRange == range(801, lower))
    #expect(try world.windowProblems(source).isEmpty)
  }

  /// Nothing takes the place of a moved row whose gap is gone: on screen it waits to leave like every such row (R11), so
  /// it moves with the page and leaves once it is off screen.
  @Test(arguments: Landing.allCases)
  mutating func aMovedGapRowWhoseGapIsGoneWaitsToLeaveWhereItLands(landing: Landing) throws {
    let hold = FakeHold()
    let (source, played) = try answerThenReport([], landing: landing, hold: hold)
    let moved = Self.gap(5_520, 1)

    tick(source)
    #expect(played.batches.first?.removedIDs == [Self.gap(5_520)])
    #expect(gapRows(source.rowIDs) == [moved])
    tick(source)
    #expect(gapRows(source.rowIDs) == [moved])
    #expect(played.batches.count == 1)

    hold.onScreen = false
    tick(source)
    #expect(gapRows(source.rowIDs) == [])
    #expect(source.changes.waitingLate.isEmpty)
    #expect(try world.windowProblems(source).isEmpty)
  }

  /// How the page lands and how the reader then comes to note 551.
  enum WayTo551: CaseIterable, Sendable {
    /// The exception puts the moved gap row at the top, and the reader scrolls on to the note below it.
    case fromTheMovedRow
    /// Note 801 stays at the top and the page lands below it; one scroll down to note 551.
    case downFrom801
    /// The same, with every row on the way at the top once.
    case downFrom801RowByRow
  }

  /// The gap stays reported, so its moved row belongs among the page's posts. A row that is no post says no side (0002,
  /// "Known limit: one range holds one stretch"): with it at the top after the fill, the next post the reader scrolls to
  /// moves the range's upper end, as it does for a reader who comes down from above to the same rows.
  @Test(arguments: WayTo551.allCases)
  mutating func aScrollFromAMovedGapRowMovesTheUpperEndLikeAScrollFromAbove(way: WayTo551) throws {
    let hold = FakeHold()
    defer { withExtendedLifetime(hold) {} }
    let exception = way == .fromTheMovedRow
    let (source, played) = try answerThenReport(
      [5_520...8_600], landing: exception ? .ownTick : .sharedTick, hold: hold)
    let moved = Self.gap(5_520, 1)

    tick(source)
    let above = (801...900).reversed().map { row($0) } + [Self.scan]
    let below = (552...650).reversed().map { row($0) } + [moved] + (1...551).reversed().map { row($0) }
    #expect(source.rowIDs == above + below)
    #expect(played.reported == (exception ? [moved] : []) && !played.refused)
    tick(source)
    #expect(played.batches.count == 1)
    #expect(source.unread.range == range(801, 550))
    #expect(source.keptUnread == 99 + 250)

    if way == .downFrom801RowByRow {
      read(Self.scan, source)
      read(row(650), source)
      #expect(source.unread.range == range(650, 550))
      #expect(source.keptUnread == 99 + 99)
      read((552...649).reversed(), source)
      read(moved, source)
    }
    read(row(551), source)
    #expect(source.unread.range == range(551, 550))
    #expect(source.keptUnread == 99)
    #expect(try world.windowProblems(source).isEmpty)
  }
}
