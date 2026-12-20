import Foundation
import HomeTimeline
import NostrKit
import Testing
import TimelineRows

@testable import TimelineSources

/// The unread range under a fallback restore (decision 0002, "Reading position and unread badge", Fallback): until the
/// user acts no end moves and the range is saved as restored, also by a list rebuilt or restarted meanwhile.
extension HomeWindowUnreadTests {
  /// The saved post (the range's upper end, where the reader stopped reading down) was deleted while away: the post
  /// below it is a fallback, inside the range. Until the user acts it moves no end, and the saved position stays the one
  /// restored, range included; a rebuilt list takes over both. Once the user acts, the reader came from the saved post
  /// above: the upper end moves to the fallback.
  @Test mutating func aFallbackMovesNoEndOfTheRangeBeforeTheUserActs() throws {
    world.insert([world.deletion(of: [post(801)], at: 1_000)])
    let position = saved(801, range: HomeUnreadRange(upper: order(801), lower: order(550)))
    let source = try world.open(saved: position)
    #expect(source.heldPosition == position)
    #expect(source.unreadCount == 99 + 250)
    read(row(800), source)
    #expect(source.unreadCount == 99 + 250)
    #expect(source.unread.range == position.unreadRange)
    #expect(source.savedPosition == position)

    let rebuildRestore = try #require(source.heldRebuildRestore)
    let rebuilt = HomeTimelineSource(authors: Set(world.authors))
    world.watch(rebuilt)
    let (window, _) = try HomeStoreReads.restoringWindow(
      world.store, authors: world.authors, saved: rebuildRestore.saved)
    rebuilt.start(window)
    rebuilt.restore(rebuildRestore)
    rebuilt.takeHeldPosition(from: source)
    world.answer(rebuilt)
    tick(rebuilt)
    #expect(rebuilt.unread.range == position.unreadRange)
    #expect(rebuilt.savedPosition == position)
    #expect(rebuilt.unreadCount == 99 + 250)

    source.restoredReferenceEnded(.touch)
    tick(source)
    #expect(source.unread.range == HomeUnreadRange(upper: order(800), lower: order(550)))
    #expect(source.unreadCount == 99 + 249)
    #expect(try world.windowProblems(source).isEmpty)
  }

  /// A list rebuilt or restarted while that fallback holds (`restores`: the rebuild's restore of what the list shows,
  /// else a restart that restored nothing) takes over the held position with its marker and range, and the side the
  /// reader enters the range from: the saved post above the fallback. Its own restore places it at the fallback, which
  /// is no side. Until the user acts it moves no end; the first act after it moves the upper end to the fallback, one
  /// post (the `heldEntryDropped` mutant leaves the side behind: the lower end moves, and the range's posts read).
  private mutating func takeOverAFallbackInsideTheRange(
    restores: Bool, mutant: HomeTimelineMutant?
  ) throws -> HomeTimelineSource {
    world.insert([world.deletion(of: [post(801)], at: 1_000)])
    let position = saved(801, range: HomeUnreadRange(upper: order(801), lower: order(550)))
    let source = try world.open(saved: position)
    read(row(800), source)
    let rebuildRestore = try #require(source.heldRebuildRestore)
    let rebuilt = HomeTimelineSource(authors: Set(world.authors), mutant: mutant)
    world.watch(rebuilt, mutant: mutant)
    let (window, _) = try HomeStoreReads.restoringWindow(
      world.store, authors: world.authors, saved: rebuildRestore.saved)
    rebuilt.start(window)
    if restores { rebuilt.restore(rebuildRestore) }
    rebuilt.takeHeldPosition(from: source)
    world.answer(rebuilt)
    tick(rebuilt)
    read(row(800), rebuilt)
    #expect(rebuilt.unreadCount == 99 + 250)
    #expect(rebuilt.unread.range == position.unreadRange)
    #expect(rebuilt.savedPosition == position)
    rebuilt.restoredReferenceEnded(.touch)
    tick(rebuilt)
    return rebuilt
  }

  @Test(arguments: [true, false], [nil, HomeTimelineMutant.heldEntryDropped])
  mutating func aTakenOverFallbackKeepsTheSideTheReaderEntersFrom(restores: Bool, mutant: HomeTimelineMutant?) throws {
    let rebuilt = try takeOverAFallbackInsideTheRange(restores: restores, mutant: mutant)
    if mutant != nil {
      #expect(rebuilt.unreadCount == 99, "the mutant moved the upper end: the check proves nothing")
      return
    }
    #expect(rebuilt.unread.range == HomeUnreadRange(upper: order(800), lower: order(550)))
    #expect(rebuilt.unreadCount == 99 + 249)
    #expect(rebuilt.savedPosition?.unreadRange == rebuilt.unread.range)
    #expect(try world.windowProblems(rebuilt).isEmpty)
  }
}
