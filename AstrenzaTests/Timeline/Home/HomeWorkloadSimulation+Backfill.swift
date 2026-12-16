import DebugTimelineWorld
import Foundation
import HomeTimeline
import NostrKit
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// The backfill exercise of the real-data workload (decision 0002, "Backfill after an absence"), which a run with
/// `backfills` makes instead of the gap loads: the app leaves and comes back on a free path, and the sync's automatic
/// backfill loads the gap rows no one tapped while the frames are checked like every other (the anchored post within
/// 1 pt, nothing applied while the list decelerates, R11 for what the backfill brings near a row on screen). The middle
/// gap row is on screen, above or below the screen, or below it while a fling coasts through the backfill's pages,
/// depending on the seed. A row on screen is not loaded until it leaves the screen; every frame checks that the
/// backfill never starts a range on a gap row the list showed when the sync last heard of it.
extension HomeWorkloadSimulation {
  enum BackfillPosition: String, CaseIterable {
    case onScreen
    case above
    case below
    /// Below the screen, the list flung while the backfill's pages arrive.
    case fling
  }

  func backfillExercise() {
    let position = BackfillPosition.allCases[Int(seed % UInt64(BackfillPosition.allCases.count))]
    guard let middle = middleGap(), case .homeGap(let gap) = source.row(middle)?.content else {
      sim.record(.workloadMissing, "no gap row in the middle of the timeline")
      return
    }
    tally.backfillPositions.append(position.rawValue)
    sim.begin("backfill-\(position.rawValue)-scroll", moving: true)
    switch position {
    case .onScreen: scroll(middle, to: .onScreen)
    case .above: scroll(middle, to: .above)
    case .below, .fling: scroll(middle, to: .below)
    }
    sim.begin("backfill-\(position.rawValue)", moving: false)
    frame { world.leave() }
    frames(20)
    if position != .fling { frame { world.returnOnFreePath() } }
    switch position {
    case .fling: flingThroughTheReturn()
    case .onScreen:
      settleBackfill()
      if !isGap(gap.range) {
        sim.record(.gapBackfilledOnScreen, "\(middle.rawValue): the row on screen was loaded")
      }
      sim.begin("backfill-onScreen-leaves", moving: true)
      scroll(middle, to: .below)
      sim.begin("backfill-onScreen-off", moving: false)
      settleBackfill()
    case .above, .below: settleBackfill()
    }
    frames(10)
    if isGap(gap.range) {
      sim.record(.workloadMissing, "\(middle.rawValue): the backfill did not load the middle gap")
    } else {
      tally.backfillLoaded += 1
    }
  }

  /// The sync still reports the newest second of `range` as a gap.
  private func isGap(_ range: ClosedRange<Int64>) -> Bool {
    world.gaps.contains { $0.contains(range.upperBound) }
  }

  /// Reads still until the backfill ended, or pages no more for a second while it waits for a row on screen.
  private func settleBackfill() {
    var idle = 0
    var waited = 0
    while world.backfill != nil, idle < 20, waited < 3_000 {
      frame()
      idle = world.isBackfilling ? 0 : idle + 1
      waited += 1
    }
  }

  /// Flings down the list and comes back on a free path in the first frame it decelerates: what the resume and the
  /// backfill bring meanwhile waits until the momentum ends.
  private func flingThroughTheReturn() {
    sim.begin("backfill-fling", moving: true)
    var speed = 40.0
    sim.momentum.isTracking = true
    for _ in 0..<ScenarioSimulation.touchFrames { frame(scroll: CGFloat(speed)) }
    sim.momentum.isTracking = false
    sim.momentum.isDecelerating = true
    let waitingBefore = waitingInserts()
    var returned = false
    while abs(speed) >= ScenarioSimulation.stopSpeed {
      speed *= ScenarioSimulation.decay
      frame(scroll: CGFloat(speed.rounded())) {
        if !returned { world.returnOnFreePath() }
      }
      returned = true
      tally.backfillHeld = max(tally.backfillHeld, waitingInserts().subtracting(waitingBefore).count)
    }
    sim.momentum.isDecelerating = false
    frame()
    frames(4)
    if tally.backfillHeld == 0 { sim.record(.workloadMissing, "the backfill brought nothing during the fling") }
    sim.begin("backfill-fling-settle", moving: false)
    settleBackfill()
  }

  /// The posts late inserts bring that wait now.
  private func waitingInserts() -> Set<EventID> {
    Set(
      source.changes.waitingLate.compactMap { waiting in
        if case .insert(let id, _) = waiting.change { id } else { nil }
      })
  }

  /// The backfill never starts a range on a gap row on screen at the end of this frame and of the one before, when the
  /// list last told the sync. A row crossing the screen's edge then is not judged: the list tells the sync from the
  /// geometry inside its tick, which a compensation later in the frame can move by a few points, and what the backfill
  /// brings near a row on screen waits like any late insert (R11). Nor is a row that comes on screen while its range
  /// loads.
  func checkBackfillOffScreen() {
    let onScreen = sim.visibleRows().compactMap { row -> ClosedRange<Int64>? in
      guard case .homeGap(let gap) = source.row(row.rowID)?.content else { return nil }
      return gap.range
    }
    let ranges = world.backfillRanges
    for range in ranges where !backfillRangesSeen.contains(range) {
      guard let row = onScreen.first(where: { $0.overlaps(range) && gapRowsOnScreen.contains($0) }) else { continue }
      sim.record(.gapBackfilledOnScreen, "the backfill loads \(range) of the gap row \(row) on screen")
    }
    backfillRangesSeen = Set(ranges)
    gapRowsOnScreen = onScreen
  }
}
