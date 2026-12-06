import SwiftUI
import TimelineSpikeKit
import UIKit

/// Measured row heights for one Dynamic Type size and width, from an offscreen sizing host that
/// renders exactly what a cell renders (`CollectionRowContent`). Heights are rounded up to whole
/// device pixels, so stacked rows stay pixel aligned.
@MainActor
final class RowHeightCache {
  struct Key: Hashable {
    var dynamicTypeSize: DynamicTypeSize
    var width: CGFloat
  }

  private(set) var key: Key
  private let scale: CGFloat
  private var heights: [TimelineRowID: CGFloat] = [:]
  private let host = UIHostingController<CollectionRowContent?>(rootView: nil)
  /// Number of measurements and their total time, for diagnostics.
  private(set) var measurements = 0
  private(set) var measuringSeconds = 0.0

  init(key: Key, scale: CGFloat) {
    self.key = key
    self.scale = scale
  }

  /// Switches to another size or width; every cached height becomes invalid.
  func reset(to key: Key) {
    self.key = key
    heights.removeAll(keepingCapacity: true)
    stale.removeAll()
  }

  func cached(_ id: TimelineRowID) -> CGFloat? { heights[id] }

  func isMeasured(_ id: TimelineRowID) -> Bool { heights[id] != nil }

  func forget(_ id: TimelineRowID) {
    heights[id] = nil
    stale.remove(id)
  }

  /// Measured rows whose state changed without an announced height change, to re-check when idle.
  private(set) var stale: Set<TimelineRowID> = []

  func markStale(_ id: TimelineRowID) { stale.insert(id) }

  /// Takes a height computed from an announced change; it is re-measured in an idle frame.
  @discardableResult
  func assume(_ id: TimelineRowID, height: CGFloat) -> CGFloat {
    let height = aligned(height)
    heights[id] = height
    stale.insert(id)
    return height
  }

  /// Measured height, or the estimate when the row was not measured yet.
  func height(_ id: TimelineRowID) -> CGFloat {
    heights[id] ?? estimate
  }

  /// Fixed estimate for rows not measured yet. Constant, so measuring one row never moves others.
  let estimate: CGFloat = 160

  /// Measures the row in its current state and caches the result.
  @discardableResult
  func measure(_ row: TimelineRowModel) -> CGFloat {
    let start = CACurrentMediaTime()
    host.rootView = CollectionRowContent(row: row, dynamicTypeSize: key.dynamicTypeSize, activation: .none)
    let fitted = host.sizeThatFits(in: CGSize(width: key.width, height: .greatestFiniteMagnitude))
    let height = aligned(fitted.height)
    heights[row.id] = height
    stale.remove(row.id)
    measurements += 1
    measuringSeconds += CACurrentMediaTime() - start
    return height
  }

  private func aligned(_ value: CGFloat) -> CGFloat {
    (value * scale).rounded(.up) / scale
  }
}
