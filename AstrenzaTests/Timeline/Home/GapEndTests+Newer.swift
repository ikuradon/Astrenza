import Foundation
import HomeTimeline
import NostrKit
import SyncCore
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

// The newer end.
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
}
