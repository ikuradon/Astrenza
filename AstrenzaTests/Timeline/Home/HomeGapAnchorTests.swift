import DebugTimelineWorld
import Foundation
import HomeTimeline
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// The position saved when the reading position is a gap row (decision 0002, "Reading position and unread badge"): a
/// gap row is never saved, so the post next to it is, at its offset in the list's layout when the position is saved.
/// The `gapAnchorStale` mutant saves the post an earlier report saved, at the offset it had then.
@MainActor
@Suite(.serialized)
struct HomeGapAnchorTests {
  /// Relay B's outage leaves a gap row in the middle of the timeline; the reader scrolls down to it and rests with it
  /// on the ruler. The position saved is the first post below the gap row, at its offset now.
  @Test(arguments: [nil, HomeTimelineMutant.gapAnchorStale])
  func aGapRowOnTheRulerSavesThePostBelowItAtItsOffsetNow(mutant: HomeTimelineMutant?) throws {
    let workload = try HomeWorkloadSimulation(seed: 3, homeMutant: mutant)
    defer { workload.tearDown() }
    let gap = try #require(Self.middleGapShown(workload))
    workload.scroll(gap, to: .anchor)
    workload.frames(10)
    let source = workload.source
    try #require(source.readingAnchor?.rowID == gap, "the gap row is not the reading position")
    let saved = try #require(source.savedPosition)
    let index = try #require(source.index(of: gap))
    let below = try #require(source.rowIDs[(index + 1)...].first(where: { source.savablePost($0) != nil }))
    let offset = try #require(workload.sim.offset(of: below))
    let savedBelow = HomeTimelineSource.rowID(saved.post) == below && abs(saved.offset - Double(offset)) < 0.01
    if mutant == nil {
      #expect(HomeTimelineSource.rowID(saved.post) == below)
      #expect(abs(saved.offset - Double(offset)) < 0.01, "saved \(saved.offset), laid out at \(offset)")
    } else {
      #expect(!savedBelow, "the mutant saved the post below the gap row at its offset now")
    }
  }

  /// The row that closes the loaded window has no post below it: the position saved is the last post above it, at its
  /// offset now (above the ruler). The list cannot rest with that row on the ruler (the content ends below it), so the
  /// test reports it as the reading position the way the list reports one.
  @Test
  func theWindowsLastRowAsTheReadingPositionSavesThePostAboveIt() throws {
    let workload = try HomeWorkloadSimulation(seed: 3)
    defer { workload.tearDown() }
    workload.frames(30)
    let source = workload.source
    let end = try #require(source.rowIDs.last)
    try #require(source.savablePost(end) == nil, "the last row is a post")
    for _ in 0..<40 { workload.frame(scroll: 600) }
    workload.frames(10)
    let endOffset = try #require(workload.sim.offset(of: end))
    source.readingAnchor = TimelineAnchor(rowID: end, offset: endOffset)
    let saved = try #require(source.savedPosition)
    let above = try #require(source.rowIDs.last(where: { source.savablePost($0) != nil }))
    let offset = try #require(workload.sim.offset(of: above))
    #expect(HomeTimelineSource.rowID(saved.post) == above)
    #expect(abs(saved.offset - Double(offset)) < 0.01, "saved \(saved.offset), laid out at \(offset)")
    #expect(saved.offset < Double(endOffset))
  }

  /// Reads still until relay B's outage left its gap row in the middle of the timeline, laid out by the list.
  private static func middleGapShown(_ workload: HomeWorkloadSimulation) -> TimelineRowID? {
    for _ in 0..<Int(HomeWorldPlan.duration / HomeWorkloadSimulation.worldStep) {
      workload.frame()
      if let gap = workload.middleGap(), workload.sim.offset(of: gap) != nil { return gap }
    }
    return nil
  }
}
