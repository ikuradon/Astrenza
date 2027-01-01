import Foundation
import HomeTimeline
import NostrKit
import Testing
import TimelineRows

@testable import TimelineSources

/// A quote among the words of its post, whose note comes late (TL-1): the words under the card are the post's own.
@MainActor @Suite(.hangCap)
struct HomeQuotePlaceTests {
  typealias Fix = HomeFixtures
  private let alice = Fix.key(1)
  private let carol = Fix.key(3)
  private let quoted: Event
  private let quoting: Event
  private let row: TimelineRowID
  private let source: HomeTimelineSource
  private let recorder = SourceBatchRecorder()
  private let hold = FakeHold()
  private let placement = Placement()

  /// Where the list shows its rows now, below its top edge.
  private final class Placement: TimelineRowPlacement {
    var offsets: [TimelineRowID: CGFloat] = [:]
    func rulerOffset(of id: TimelineRowID) -> CGFloat? { offsets[id] }
    func shows(_ id: TimelineRowID, atRulerOffset offset: CGFloat) -> Bool { true }
  }

  init() throws {
    quoted = Fix.event(Fix.key(3), 50, tags: [["content-warning", "spoiler"]], content: "the quoted note")
    let address = try NostrURI.uri(for: .note(quoted.id))
    quoting = Fix.event(Fix.key(1), 100, content: "words before \(address) and words after")
    row = HomeTimelineSource.rowID(quoting.id)
    source = HomeTimelineSource(authors: [Fix.key(1)])
    source.addApplyObserver { [recorder] in recorder.batches.append($0) }
    source.growthHold = hold
    source.rowPlacement = placement
    source.start([quoting], cut: false)
    recorder.tick(source)
    recorder.batches = []
  }

  private var shown: HomePost? {
    guard case .post(let post)? = source.row(row)?.content else { return nil }
    return post
  }

  private var card: HomeQuoteLayout? { shown.map(HomeTimelineSource.layout)?.quote }

  @Test func theCardGrowsAtOnceUnderTheTopOfItsRow() {
    (hold.rowsOnScreen, placement.offsets) = ([row], [row: 40])
    source.receive([quoted])
    recorder.tick(source)
    #expect(card == .covered)
    #expect(recorder.batches.last?.heightChanges.keys.sorted() == [row])
  }

  /// With the top of the row above the screen the card waits until all of the row has left it, and nothing says that
  /// something waits. What else comes for the post shows meanwhile.
  @Test func theCardWaitsWhileTheWordsUnderItAreRead() {
    (hold.rowsOnScreen, placement.offsets) = ([row], [row: -40])
    source.receive([quoted])
    recorder.tick(source)
    #expect(card == .small && source.waitingLateCount == 0)
    source.receive([Fix.profile(alice, 10, name: "Alice")])
    // Nobody pulled: the reader came back to the list.
    source.showWaitingRows()
    placement.offsets = [row: 40]
    recorder.tick(source)
    #expect(shown?.profile?.name == "Alice" && card == .small)
    #expect(recorder.batches.allSatisfy { $0.heightChanges.isEmpty })
    hold.rowsOnScreen = []
    recorder.tick(source)
    #expect(card == .covered)
    #expect(recorder.batches.last?.heightChanges.keys.sorted() == [row])
  }

  /// "Show" is the reader's own tap.
  @Test func whatTheReaderAskedForDoesNotWait() {
    source.receive([quoted])
    recorder.tick(source)
    (hold.rowsOnScreen, placement.offsets) = ([row], [row: -40])
    source.perform(.revealQuote(quoting.id))
    recorder.tick(source)
    #expect(card == .note(media: nil))
  }

  /// The note goes again while its card waits: nothing is left to wait for, and the card says so at the height it has.
  @Test func aNoteDeletedWhileItsCardWaitsLeavesNothingWaiting() {
    (hold.rowsOnScreen, placement.offsets) = ([row], [row: -40])
    source.receive([quoted])
    recorder.tick(source)
    source.receive([Fix.deletion(carol, 200, of: [quoted.id])])
    recorder.tick(source)
    #expect(source.changes.waitingLate.isEmpty)
    #expect(card == .small && shown?.card?.note?.isDeleted == true)
    #expect(recorder.batches.allSatisfy { $0.heightChanges.isEmpty })
  }
}
