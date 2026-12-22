import HomeTimeline
import NostrKit
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// The arrow of a load row (spec H4) points at the end its tap loads from where the row is: up in the upper half of the
/// screen, down in the lower half, changing as the row scrolls.
@MainActor
@Suite(.serialized)
struct HomeLoadArrowTests {
  typealias List = GapEndTests.GapList
  typealias Gap = GapEndTests

  @Test func theArrowTurnsWhereTheTapTurns() throws {
    let list = List()
    defer { list.sim.tearDown() }
    let gap = Gap.gapID
    let height = list.sim.collectionView.bounds.height
    try list.place(gap, at: (height * 0.7).rounded())
    let row = try #require(list.source.row(gap))
    let rowHeight = try #require(LoadRowExceptionTests.height(gap, in: list.sim))
    #expect(row.loadEnd == .newer && row.loadEnd.arrow == "arrow.down.circle")
    list.sim.beginSetup("scroll the row up")
    list.sim.momentum.isTracking = true
    var turns = 0
    var shown = row.loadEnd
    for _ in 0..<Int(height * 0.5 / 5) {
      list.sim.step(scroll: 5)
      let tap = try #require(list.sim.controller.loadTap(gap))
      #expect(row.loadEnd == tap.end, "the arrow and the tap disagree")
      if row.loadEnd != shown { turns += 1 }
      shown = row.loadEnd
    }
    list.sim.momentum.isTracking = false
    #expect(turns == 1 && row.loadEnd == .older && row.loadEnd.arrow == "arrow.up.circle")
    #expect(LoadRowExceptionTests.height(gap, in: list.sim) == rowHeight, "the arrow changed the row's height")
    // The tap loads what the arrow says.
    list.sim.controller.loadRowTapped(gap)
    guard list.requests.count == 1, case .older = list.requests[0].end else {
      Issue.record("the tap loaded \(list.requests)")
      return
    }
  }

  /// A profile's rows load their newer end wherever they are.
  @Test func aProfilesArrowPointsDownInTheUpperHalfToo() throws {
    let list = List(profile: true)
    defer { list.sim.tearDown() }
    try list.place(Gap.gapID, at: 100)
    #expect(list.source.row(Gap.gapID)?.loadEnd == .newer)
  }
}
