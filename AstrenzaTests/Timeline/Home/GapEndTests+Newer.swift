import Foundation
import HomeTimeline
import NostrKit
import SyncCore
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

// The newer end, and a profile list's gap row.
extension GapEndTests {
  /// A newer end with the gap row as the row the list keeps in place (as a source asks for it) keeps the post above
  /// the row, as before; the `gapRowHeld` mutant keeps the gap row, and that post moves up by the loaded posts.
  @Test(arguments: [nil, CollectionTimelineMutant.gapRowHeld])
  func aNewerEndOnTheRowKeptInPlaceKeepsThePostAbove(mutant: CollectionTimelineMutant?) throws {
    let list = GapList(mutant: mutant)
    defer { list.sim.tearDown() }
    let gap = Self.gapID
    try list.place(gap, at: -10)
    try #require(list.anchor == gap, "the gap row is not the row the list keeps in place")
    let above = try #require(list.index(gap).map { list.source.rowIDs[$0 - 1] })
    let before = try #require(list.sim.offset(of: above))
    list.sim.begin("load", moving: false)
    list.sim.step { list.source.loadGap(gap, end: .newer) }
    list.deliver(Array(Self.newerPosts[..<6]))
    let after = try #require(list.sim.offset(of: above))
    if mutant == nil {
      #expect(abs(after - before) <= ContainerSimulation.threshold, "\(above.rawValue) moved \(after - before) pt")
      #expect(list.sim.violations.isEmpty, "\(list.sim.violations.prefix(3))")
    } else {
      #expect(abs(after - before) > ContainerSimulation.threshold, "the mutant kept the post above")
    }
  }

  /// A newer end's posts land above the gap row, below the post above it, where their order puts them; the
  /// `fillBelowGap` mutant puts them right below the row.
  @Test(arguments: [nil, HomeTimelineMutant.fillBelowGap])
  func aNewerEndsPostsLandAboveTheRow(homeMutant: HomeTimelineMutant?) throws {
    let list = GapList(homeMutant: homeMutant)
    defer { list.sim.tearDown() }
    try #require(try list.place(.lowerHalf) == .newer)
    list.tap()
    list.deliver(Array(Self.newerPosts[..<6]))
    let row = try #require(list.index(Self.gapID))
    let first: [TimelineRowID] = Self.ids(Array(Self.newerPosts[..<6]))
    let landed: [Int] = try first.map { (id: TimelineRowID) -> Int in try #require(list.index(id)) }
    if homeMutant == nil {
      #expect(landed.allSatisfy { $0 < row }, "a newer end's post below the gap row")
    } else {
      #expect(landed.contains { $0 > row }, "the mutant put no post below the gap row")
    }
  }

  /// A profile list's gap row loads its newer end from either half: an upper-half tap with the row kept in place asks
  /// the whole range from the newer end, its posts apply as they come, named as filled from the newer end, and the
  /// post above the row stays within 1 pt.
  @Test func anUpperHalfTapOnAProfileGapRowAnchorsAsTheNewerEnd() throws {
    let list = GapList(profile: true)
    defer { list.sim.tearDown() }
    let gap = Self.gapID
    try #require(try list.place(.top) == .older, "the row at the top is not in the upper half")
    try #require(list.anchor == gap, "the gap row is not the row the list keeps in place")
    let above = try #require(list.index(gap).map { list.source.rowIDs[$0 - 1] })
    let before = try #require(list.sim.offset(of: above))

    list.tap()
    #expect(list.requests.first?.range == Self.gap)
    #expect(list.requests.first?.end == .newer)
    let counted = list.batches.count
    let posts: [Event] = (0..<6).map { (index: Int) -> Event in Self.post(Self.alice, 95_000 - 300 * Int64(index)) }
    list.deliver(posts)

    let applied = list.batchesInserting(Self.ids(posts), since: counted)
    #expect(applied.count == 1)
    #expect(applied.first?.filledGaps == [gap])
    #expect(applied.first?.end(of: gap) == .newer)
    let after = try #require(list.sim.offset(of: above))
    #expect(abs(after - before) <= ContainerSimulation.threshold, "\(above.rawValue) moved \(after - before) pt")
    #expect(list.sim.violations.isEmpty, "\(list.sim.violations.prefix(3))")
  }
}
