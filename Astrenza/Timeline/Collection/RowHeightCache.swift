import SwiftUI
import TimelineSources
import TimelineSpikeKit
import UIKit

/// Measured row heights for one Dynamic Type size, look of the rows and width, from an offscreen sizing host that
/// renders exactly what a cell renders (`CollectionRowContent`). Heights are rounded up to whole
/// device pixels, so stacked rows stay pixel aligned.
@MainActor
final class RowHeightCache {
  struct Key: Hashable {
    var dynamicTypeSize: DynamicTypeSize
    var look = RowLook()
    var width: CGFloat
  }

  private(set) var key: Key
  private let scale: CGFloat
  #if DEBUG
    typealias MeasurementReuse = @MainActor (TimelineRowModel, Key, CGFloat, () -> CGFloat) -> CGFloat
    var reuseMeasurement: MeasurementReuse?
  #endif
  private var heights: [TimelineRowID: CGFloat] = [:]
  private let host = UIHostingController<MeasuredRow?>(rootView: nil)
  /// Identity of the measured view; changes when the row the host shows is measured again.
  private var generation = 0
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
    #if DEBUG
      let height = reuseMeasurement?(row, key, scale) { fit(row) } ?? fit(row)
    #else
      let height = fit(row)
    #endif
    heights[row.id] = height
    stale.remove(row.id)
    return height
  }

  private func fit(_ row: TimelineRowModel) -> CGFloat {
    let start = CACurrentMediaTime()
    // The host shows the row it measured last. When that row changed in this frame, the host has not
    // processed the change yet and an equal root view is not re-evaluated (it would return the old
    // size), so the same row is measured as a new view.
    if host.rootView?.content.row === row { generation += 1 }
    host.rootView = MeasuredRow(
      content: CollectionRowContent(row: row, dynamicTypeSize: key.dynamicTypeSize, look: key.look, activation: .none),
      generation: generation)
    let fitted = host.sizeThatFits(in: CGSize(width: key.width, height: .greatestFiniteMagnitude))
    let height = aligned(fitted.height)
    #if DEBUG
      verify(height, of: row)
    #endif
    measurements += 1
    measuringSeconds += CACurrentMediaTime() - start
    return height
  }

  #if DEBUG
    /// Debug builds with `-TimelineCollectionVerifyMeasurements YES`: every measurement must match a
    /// fresh sizing host (the reused host must never return a stale size). Off by default, as it
    /// doubles the cost of measuring.
    private static let verifiesMeasurements = UserDefaults.standard.bool(forKey: "TimelineCollectionVerifyMeasurements")

    private func verify(_ height: CGFloat, of row: TimelineRowModel) {
      guard Self.verifiesMeasurements else { return }
      let fresh = UIHostingController(
        rootView: CollectionRowContent(
          row: row, dynamicTypeSize: key.dynamicTypeSize, look: key.look, activation: .none))
      let expected = aligned(fresh.sizeThatFits(in: CGSize(width: key.width, height: .greatestFiniteMagnitude)).height)
      assert(height == expected, "row \(row.id.rawValue) measured \(height), a fresh host \(expected)")
    }
  #endif

  /// Rounds up to whole device pixels. A value within float noise of a pixel boundary is that pixel: an
  /// aligned height plus whole points (`assume`) must stay exact, not gain a pixel from the noise. The end space below
  /// the last row is aligned the same way (`CollectionTimelineController.endSpace(reaching:)`).
  func aligned(_ value: CGFloat) -> CGFloat {
    let pixels = value * scale
    let nearest = pixels.rounded()
    return (abs(pixels - nearest) < Self.pixelNoise ? nearest : pixels.rounded(.up)) / scale
  }

  /// The device pixel boundary nearest `value`, as UIKit rounds a content offset.
  func nearestPixel(_ value: CGFloat) -> CGFloat {
    (value * scale).rounded() / scale
  }

  /// Float noise of a pixel count, far below anything a layout produces.
  private static let pixelNoise: CGFloat = 1e-6
}

/// The sizing host's root view: the cell content with an identity.
private struct MeasuredRow: View {
  let content: CollectionRowContent
  let generation: Int

  var body: some View {
    content.id(generation)
  }
}
