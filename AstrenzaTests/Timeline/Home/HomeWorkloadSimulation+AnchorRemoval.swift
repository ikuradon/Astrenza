import AstrenzaCore
import DebugTimelineWorld
import Foundation
import HomeTimeline
import NostrKit
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// The removed anchor exercise of the real-data workload (decision 0002, "Removed anchor"): right before the first pill
/// tap, the authors of the post the list keeps in place and of the post right below it delete them. Both rows are on
/// screen, so the removals wait under R11, and the tap applies them in one batch with the anchored row among them. The
/// rows are picked from the live list at that moment, so the case runs whatever the device's text layout.
extension HomeWorkloadSimulation {
  func removeAnchoredRows() {
    guard let anchor = sim.pinnedRow, Self.isPostRow(anchor), let index = source.index(of: anchor) else {
      sim.record(.workloadMissing, "the removed anchor exercise found no anchored post")
      return
    }
    let ids = source.rowIDs
    let below = ids.index(after: index) < ids.count ? ids[ids.index(after: index)] : nil
    let rows = [anchor] + [below].compactMap { $0 }.filter(Self.isPostRow)
    for row in rows {
      guard let post = source.post(row), let signer = HomeWorld.signer(of: post.author) else { continue }
      world.publish(
        signer.sign(
          createdAt: World.epoch + worldTime / 1000 + 3, kind: 5, tags: [["e", post.id.hex]],
          content: "removed anchor exercise"))
    }
    // The deletions reach the source in the next frames; the static phase keeps the anchored row in place meanwhile.
    for _ in 0..<20 where !waitsRemoval(of: anchor) { frame() }
    if !waitsRemoval(of: anchor) {
      sim.record(.workloadMissing, "the anchored post's removal did not wait for the pill")
    }
  }

  private func waitsRemoval(of id: TimelineRowID) -> Bool {
    source.changes.waitingLate.contains { waiting in
      if case .remove(let removed) = waiting.change { return removed == id }
      return false
    }
  }
}
