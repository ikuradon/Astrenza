import TimelineSpikeKit
import UIKit

@testable import Astrenza

/// The container's layout and bounds at one moment (content coordinates), for judging positions afterwards.
@MainActor
struct LayoutSnapshot {
  let bounds: CGRect
  private let indexByID: [TimelineRowID: Int]
  private let tops: [CGFloat]
  private let heights: [CGFloat]

  init(controller: CollectionTimelineController) {
    bounds = controller.collectionView?.bounds ?? .zero
    indexByID = controller.indexByID
    heights = controller.layout.heights
    tops = controller.layout.tops
  }

  func frame(of id: TimelineRowID) -> CGRect? {
    guard let index = indexByID[id], index < heights.count else { return nil }
    return CGRect(x: 0, y: tops[index], width: bounds.width, height: heights[index])
  }
}
