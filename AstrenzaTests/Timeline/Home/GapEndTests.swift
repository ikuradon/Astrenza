import Foundation
import HomeTimeline
import NostrKit
import SyncCore
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// A gap row tapped through the list in the frame-stepped container (decision 0002, "Gap load"): the tap loads the end
/// the row's place names (`LoadEnd.at`). From the upper half, the older end: a slice from the row's oldest end, whose
/// posts wait while relays answer and apply in one batch when the load ended, between the gap left (above them) and
/// the row's lower neighbour; when the gap row is the row the list keeps in place, that neighbour keeps its place, and
/// when a post above holds the top, that post does. From the lower half, the newer end as before: its posts apply as
/// they come, above the row, and the post read above stays. Every case is judged frame by frame (the kept row within
/// 1 pt, nothing moving during a momentum, R11), and the kept row is also measured directly, since the simulation's
/// judge follows the end the batch names.
@MainActor
@Suite(.serialized)
struct GapEndTests {
  typealias Fix = HomeFixtures
  static let alice = Fix.key(1)
  static let bob = Fix.key(2)
  /// The missing range: between the newer posts (100000 down to 96100) and the older ones (50000 down to 46100).
  static let gap: ClosedRange<Int64> = 50_001...96_000
  static var gapID: TimelineRowID { HomeGap.rowID(lowerBound: gap.lowerBound) }
  /// The slice of the first older end (an hour from the gap's oldest end), and the gap left after it.
  static let slice: ClosedRange<Int64> = 50_001...53_601
  static let left: ClosedRange<Int64> = 53_602...96_000
  static var leftID: TimelineRowID { HomeGap.rowID(lowerBound: left.lowerBound) }

  /// What an older end's slice brings, newest first, in two batches; and a newer end's first batch.
  static let olderPosts: [Event] = (0..<12).map { (index: Int) -> Event in post(bob, 53_000 - 250 * Int64(index)) }
  static let newerPosts: [Event] = (0..<12).map { (index: Int) -> Event in post(bob, 95_000 - 300 * Int64(index)) }

  static func post(_ author: PublicKey, _ second: Int64) -> Event {
    let words: Int = 4 + Int(second / 100 % 37)
    let content: String = "post \(second) " + String(repeating: "word ", count: words)
    return Fix.event(author, second, content: content)
  }

  /// 40 posts a hundred seconds apart from second `newest` down, by `author` and `other` in turn.
  static func page(from newest: Int64, _ author: PublicKey, _ other: PublicKey) -> [Event] {
    (0..<40).map { (index: Int) -> Event in
      let second: Int64 = newest - 100 * Int64(index)
      return post(index % 2 == 0 ? author : other, second)
    }
  }

  static func ids(_ events: [Event]) -> [TimelineRowID] { events.map { HomeTimelineSource.rowID($0.id) } }

  /// Where the gap row is when it is tapped.
  enum Place: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// Its top 10 pt above the ruler: the row the list keeps in place.
    case top
    /// Its top a quarter down the area between the insets, under the post the list keeps in place.
    case upperHalf
    /// Its top 10 pt below the middle of the area between the insets.
    case lowerHalf

    var testDescription: String { rawValue }
  }

  /// The gap row as the row the list keeps in place, tapped through the list: an upper-half tap, so the older end. Its
  /// slice's posts arrive in two batches and nothing moves; when the load ends, one batch brings them between the gap
  /// left and the row's lower neighbour, which stays within 1 pt. The `olderFillInPieces` mutant applies each batch as
  /// it comes; the `gapOlderKeepsAbove` mutant labels the batch the newer end, so the list keeps the post above the
  /// row and the lower neighbour moves down by the posts.
  @Test(arguments: [nil, HomeTimelineMutant.olderFillInPieces, .gapOlderKeepsAbove])
  func anUpperHalfTapOnTheRowKeptInPlaceKeepsItsLowerNeighbour(homeMutant: HomeTimelineMutant?) throws {
    let list = GapList(homeMutant: homeMutant)
    defer { list.sim.tearDown() }
    let gap = Self.gapID
    try #require(try list.place(.top) == .older, "the row at the top is not in the upper half")
    try #require(list.anchor == gap, "the gap row is not the row the list keeps in place")
    let neighbour = try #require(list.below(gap))
    let before = try #require(list.sim.offset(of: neighbour))

    list.tap()
    #expect(list.requests.count == 1)
    #expect(list.requests.first?.range == Self.gap)
    #expect(list.requests.first?.end == .older(span: 3_600))
    let counted = list.batches.count
    list.deliver(Array(Self.olderPosts[..<6]))
    list.deliver(Array(Self.olderPosts[6...]))
    let posts = Self.ids(Self.olderPosts)
    if homeMutant == .olderFillInPieces {
      #expect(list.batchesInserting(posts, since: counted).count == 2, "the mutant parked the posts")
      return
    }
    #expect(posts.allSatisfy { list.index($0) == nil }, "an older end's post showed while relays answered")
    let during: CGFloat = try #require(list.sim.offset(of: neighbour))
    #expect(abs(during - before) <= ContainerSimulation.threshold)

    list.end(gaps: [Self.left])
    list.sim.idle(4)

    #expect(list.batchesInserting(posts, since: counted).count == 1)
    let after = try #require(list.sim.offset(of: neighbour))
    if homeMutant == .gapOlderKeepsAbove {
      #expect(after - before > ContainerSimulation.threshold, "the mutant kept the lower neighbour")
      return
    }
    #expect(abs(after - before) <= ContainerSimulation.threshold, "\(neighbour.rawValue) moved \(after - before) pt")
    #expect(list.sim.olderEndHolds == 1)
    let left = try #require(list.index(Self.leftID), "the gap left has no row")
    let below = try #require(list.index(neighbour))
    #expect(list.index(gap) == nil)
    let between: [TimelineRowID] = Array(list.source.rowIDs[(left + 1)..<below])
    #expect(between == posts, "the posts are not between the gap left and \(neighbour)")
    #expect(list.sim.violations.isEmpty, "\(list.sim.violations.prefix(3))")
  }

  /// The gap row a quarter down the screen, under the post the list keeps in place: an upper-half tap loads the older
  /// end, a touch after the tap ends its token, and when the load ends (with a newer post stored in the same frame, a
  /// top insert in the same batch) that post stays within 1 pt; the posts land below it, pushing the gap row's lower
  /// neighbour down.
  @Test func anUpperHalfTapUnderAPostKeepsThatPostAfterATouch() throws {
    let list = GapList()
    defer { list.sim.tearDown() }
    try #require(try list.place(.upperHalf) == .older, "the row a quarter down is not in the upper half")
    let anchor = try #require(list.anchor)
    try #require(anchor != Self.gapID && list.source.post(anchor) != nil, "a post above is not the row kept")
    let before = try #require(list.sim.offset(of: anchor))

    list.tap()
    #expect(list.requests.first?.end == .older(span: 3_600))
    list.touch()
    #expect(list.sim.controller.tapToken == nil, "the touch did not end the tap's token")
    let counted = list.batches.count
    list.deliver(Array(Self.olderPosts[..<6]))
    list.deliver(Array(Self.olderPosts[6...]))
    let top = Self.post(Self.alice, 100_500)
    list.end(gaps: [Self.left], also: [top])
    list.sim.idle(4)

    let applied = list.batchesInserting(Self.ids(Self.olderPosts), since: counted)
    #expect(applied.count == 1)
    #expect(applied.first?.insertedIDs.contains(HomeTimelineSource.rowID(top.id)) == true, "no top insert with it")
    #expect(applied.first?.end(of: Self.gapID) == .older)
    let after = try #require(list.sim.offset(of: anchor))
    #expect(abs(after - before) <= ContainerSimulation.threshold, "\(anchor.rawValue) moved \(after - before) pt")
    #expect(list.sim.violations.isEmpty, "\(list.sim.violations.prefix(3))")
  }

  /// A lower-half tap loads the newer end as before: the whole range, its posts applied as they come above the row,
  /// and the post the list keeps in place stays within 1 pt; the row leaves when the load closed the gap.
  @Test func aLowerHalfTapLoadsTheNewerEndAsBefore() throws {
    let list = GapList()
    defer { list.sim.tearDown() }
    try #require(try list.place(.lowerHalf) == .newer, "the row below the middle is not in the lower half")
    let anchor = try #require(list.anchor)
    let before = try #require(list.sim.offset(of: anchor))

    list.tap()
    #expect(list.requests.first?.range == Self.gap)
    #expect(list.requests.first?.end == .newer)
    let counted = list.batches.count
    list.deliver(Array(Self.newerPosts[..<6]))
    let first = Self.ids(Array(Self.newerPosts[..<6]))
    let row = try #require(list.index(Self.gapID))
    let aboveRow: Bool = first.allSatisfy { (id: TimelineRowID) -> Bool in
      guard let index = list.index(id) else { return false }
      return index < row
    }
    #expect(aboveRow, "a newer end's post did not apply at once")
    list.deliver(Array(Self.newerPosts[6...]))
    list.end(gaps: [])
    list.sim.idle(4)

    #expect(list.batchesInserting(Self.ids(Self.newerPosts), since: counted).count == 2)
    #expect(list.index(Self.gapID) == nil)
    let after = try #require(list.sim.offset(of: anchor))
    #expect(abs(after - before) <= ContainerSimulation.threshold, "\(anchor.rawValue) moved \(after - before) pt")
    #expect(list.sim.violations.isEmpty, "\(list.sim.violations.prefix(3))")
  }

  /// An older end whose load ends while the list decelerates waits for the momentum's end with everything stored
  /// meanwhile (a top insert, another post of the slice): nothing moves during it, and one batch brings it all
  /// after it, the gap row's lower neighbour kept within 1 pt.
  @Test func anOlderEndThatEndsDuringAMomentumAppliesAfterIt() throws {
    let list = GapList()
    defer { list.sim.tearDown() }
    let gap = Self.gapID
    try #require(try list.place(.top) == .older)
    try #require(list.anchor == gap, "the gap row is not the row the list keeps in place")
    let neighbour = try #require(list.below(gap))
    let before = try #require(list.sim.offset(of: neighbour))
    list.tap()
    let counted = list.batches.count
    list.deliver(Array(Self.olderPosts[..<6]))

    list.sim.begin("coast", moving: true)
    list.sim.momentum.isDecelerating = true
    list.sim.idle(2)
    let top = Self.post(Self.alice, 100_500)
    let rest: [Event] = Array(Self.olderPosts[6...])
    let also: [Event] = [top] + rest
    list.end(gaps: [Self.left], also: also)
    list.sim.idle(3)
    let posts = Self.ids(Self.olderPosts)
    #expect(list.batchesInserting(posts, since: counted).isEmpty, "an older end applied during the momentum")
    #expect(list.index(gap) != nil)
    list.sim.momentum.isDecelerating = false
    list.sim.step()
    list.sim.idle(3)

    let applied = list.batchesInserting(posts, since: counted)
    #expect(applied.count == 1)
    let inserted: Set<TimelineRowID> = Set(applied.first?.insertedIDs ?? [])
    #expect(Set(posts).isSubset(of: inserted), "the posts applied in pieces")
    #expect(applied.first?.insertedIDs.contains(HomeTimelineSource.rowID(top.id)) == true)
    #expect(list.index(gap) == nil)
    let after = try #require(list.sim.offset(of: neighbour))
    #expect(abs(after - before) <= ContainerSimulation.threshold, "\(neighbour.rawValue) moved \(after - before) pt")
    #expect(list.sim.violations.isEmpty, "\(list.sim.violations.prefix(3))")
  }

  /// A cut slice: its hole keeps the gap row right above the lower neighbour, below the posts it brought, and the gap
  /// above the slice gets a row above them, in one batch; the neighbour stays within 1 pt.
  @Test func aCutSlicesHoleKeepsItsRowAboveTheLowerNeighbour() throws {
    let list = GapList()
    defer { list.sim.tearDown() }
    let gap = Self.gapID
    try #require(try list.place(.top) == .older)
    try #require(list.anchor == gap, "the gap row is not the row the list keeps in place")
    let neighbour = try #require(list.below(gap))
    let before = try #require(list.sim.offset(of: neighbour))
    list.tap()
    let brought = Array(Self.olderPosts[..<6])
    list.deliver(brought)
    let hole: ClosedRange<Int64> = 50_001...(brought.last.map { $0.createdAt - 1 } ?? 50_001)
    list.end(gaps: [hole, Self.left], cut: true)
    list.sim.idle(4)

    let row = try #require(list.index(gap), "the hole's row left")
    #expect(list.below(gap) == neighbour)
    let left = try #require(list.index(Self.leftID))
    let between: [TimelineRowID] = Array(list.source.rowIDs[(left + 1)..<row])
    #expect(between == Self.ids(brought))
    let after = try #require(list.sim.offset(of: neighbour))
    #expect(abs(after - before) <= ContainerSimulation.threshold, "\(neighbour.rawValue) moved \(after - before) pt")
    #expect(list.sim.violations.isEmpty, "\(list.sim.violations.prefix(3))")
  }
}
