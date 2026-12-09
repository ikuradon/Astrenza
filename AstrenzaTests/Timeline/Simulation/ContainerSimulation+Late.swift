import TimelineSpikeKit
import UIKit

@testable import Astrenza

extension ContainerSimulation {
  /// Rule R11, judged from the geometry before this frame's batches (after the user's motion): every late insert
  /// (`isLateInsert`: a row of the synthetic source's `l` stream, or one the home source inserted late) landed at a
  /// boundary outside the collection view's bounds, and every late removal (`isLateRemoval`) was outside them.
  func checkLateChangesOffScreen(_ geometry: LayoutSnapshot) {
    var onScreen: [String] = []
    for batch in frameBatches {
      let late = Set(batch.insertedIDs.filter(isLateInsert))
      for (index, id) in batch.rowIDs.enumerated() where late.contains(id) {
        guard index > 0 else {
          // Above the first row: the content's top.
          if geometry.bounds.minY < 0 && geometry.bounds.maxY > 0 { onScreen.append("insert above the first row") }
          continue
        }
        let above = batch.rowIDs[index - 1]
        guard !late.contains(above), let frame = geometry.frame(of: above) else { continue }
        if frame.maxY > geometry.bounds.minY && frame.maxY < geometry.bounds.maxY {
          onScreen.append("insert below \(above.rawValue) at \(Self.format(Double(frame.maxY - geometry.bounds.minY)))")
        }
      }
      for id in batch.removedIDs where isLateRemoval(id) {
        guard let frame = geometry.frame(of: id) else { continue }
        if frame.maxY > geometry.bounds.minY && frame.minY < geometry.bounds.maxY {
          onScreen.append("removal of \(id.rawValue) at \(Self.format(Double(frame.minY - geometry.bounds.minY)))")
        }
      }
    }
    guard !onScreen.isEmpty else { return }
    record(.lateChangeOnScreen, onScreen.joined(separator: ", ") + " pt from the bounds' top; \(state())")
  }
}
