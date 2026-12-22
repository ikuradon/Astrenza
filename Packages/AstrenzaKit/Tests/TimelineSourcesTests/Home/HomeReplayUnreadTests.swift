import Foundation
import HomeTimeline
import NostrKit
import Testing
import TimelineRows

@testable import TimelineSources

/// The home replay's scan steps on its numbers (decision 0002, "Gap load, Anchoring"): 200 notes, the reader saved in
/// their middle, 950 notes stored while the app is away, then jumps to the relaunched list's scan row and a tap on it:
/// the newer end, the older end with its token ended, and the older end again. The jumps show the reader none of the
/// posts they pass, so unread posts lie on both sides of the row at the last tap. The unread badge's tap before it reads
/// every post, and only then may the exception run.
@MainActor
struct HomeReplayUnreadTests {
  typealias Token = HomeTapTokenTests
  static let scan = HomeTimelineSource.scanRowID
  let world = HomeWindowWorld()

  /// The list places the scan row by a jump and reports its R6 pick, `above` rows higher; returns the row's lower
  /// neighbour.
  private func place(_ source: HomeTimelineSource, above: Int, now: inout Double) throws -> TimelineRowID {
    let anchor = TimelineAnchor(rowID: Self.scan, offset: 200)
    source.requestRestore(anchor, holdsPosition: false)
    source.didRestore()
    source.readingAnchor = anchor
    let index = try #require(source.index(of: Self.scan), "the scan row left")
    source.readingAnchor = TimelineAnchor(rowID: source.rowIDs[index - above], offset: -5)
    now += 1
    source.tick(now: now)
    return source.rowIDs[index + 1]
  }

  @Test(arguments: [Int64(200), 100], [false, true])
  func theUnreadBadgesTapBeforeTheLastScanStepLetsTheExceptionRun(marker: Int64, tapped: Bool) throws {
    let all = world.notes(1...1_150)
    let post = { (second: Int64) in all[1_150 - Int(second)] }
    let source = try world.open(
      saved: HomeSavedPosition(post: post(100).id, offset: 0, marker: HomeWindowWorld.order(post(marker))))
    var batches: [TimelineApplyBatch] = []
    source.addApplyObserver { batches.append($0) }
    var now = 1.0
    _ = try place(source, above: 6, now: &now)
    source.loadGap(Self.scan, end: .newer)
    now += 1
    source.tick(now: now)
    _ = try place(source, above: 3, now: &now)
    source.loadRowTapped(Token.tap(Self.scan, .older, token: 1))
    source.loadGap(Self.scan, end: .older)
    source.tapTokenEnded(1, reason: .foreignOffset)
    now += 1
    source.tick(now: now)

    if tapped {
      source.jumpToNewest()
      now += 1
      source.tick(now: now)
      let jump = try #require(source.pendingRestore)
      #expect(jump.rowID == source.rowIDs.first)
      source.didRestore()
      source.readingAnchor = jump
      #expect(source.unreadCount == 0)
    }
    let kept = try place(source, above: 3, now: &now)
    #expect((source.savedPosition?.unreadRange == nil) == tapped)
    #expect(source.unreadOnBothSides(keeping: kept) == !tapped)

    source.loadRowTapped(Token.tap(Self.scan, .older, token: 2))
    source.loadGap(Self.scan, end: .older)
    source.tick(now: now + 1)
    source.tick(now: now + 2)
    #expect(batches.last?.tapToken == 2)
    #expect(source.unreadOnBothSides(keeping: kept) == !tapped, "the answer changed with the fill")
    #expect(try world.windowProblems(source).isEmpty)
  }
}
