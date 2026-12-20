import Foundation
// Re-exported rather than imported by each user: the app, the tools and the tests that use the row ids and the
// synthetic rows keep importing this module alone, and every file of this module sees it too.
@_exported import TimelineRows

/// A row's marker frame, for anchor picking.
public struct RowFrame: Hashable, Sendable {
  public let rowID: TimelineRowID
  public let minY: Double
  public let height: Double

  public init(rowID: TimelineRowID, minY: Double, height: Double) {
    self.rowID = rowID
    self.minY = minY
    self.height = height
  }
}

/// Picks anchors with the binding rule shared by every implementation.
public enum AnchorPicker {
  /// The top anchor (anchor rule R6, owner decision 2026-12-08, decision 0002). The ruler is the top edge of
  /// the visible area (`rulerY`), which ends at `bottomY`. The row that contains the ruler is the anchor while
  /// it is more than half visible: its visible part below the ruler (clipped at `bottomY`) is strictly more
  /// than half of its own height, or strictly more than half of the visible area's height (a post taller
  /// than the screen that fills most of it stays the anchor). Otherwise the next visible row is the anchor;
  /// if no later row is visible, the containing row stays the anchor. Without a row containing the ruler,
  /// the first row whose top is at or below the ruler is the anchor.
  ///
  /// Returns the row and its offset from the ruler (`minY - rulerY`). "At the ruler" allows
  /// `ProbeViewport.visibilityTolerance` (content-to-window conversion noise at a large content offset puts
  /// a row placed exactly at the ruler a few 1e-10 pt above it): such a row does not contain the ruler, and a
  /// row ending within the tolerance below the ruler does not either; and "more than half" means more than half
  /// plus the tolerance, on each criterion. The container's reference, the probe,
  /// the evaluator, the simulation and the restore all pick through this function.
  public static func topAnchor(
    rows: [RowFrame], rulerY: Double, bottomY: Double
  ) -> (frame: RowFrame, offset: Double)? {
    let tolerance = ProbeViewport.visibilityTolerance
    let sorted = rows.filter { $0.height > 0 }.sorted { $0.minY < $1.minY }
    guard
      let index = sorted.lastIndex(where: {
        $0.minY < rulerY - tolerance && $0.minY + $0.height > rulerY + tolerance
      })
    else {
      return sorted.first { $0.minY >= rulerY - tolerance }.map { ($0, $0.minY - rulerY) }
    }
    let containing = sorted[index]
    let shown = min(containing.minY + containing.height, bottomY) - rulerY
    // "More than half" by more than the tolerance on each criterion: exactly half with conversion noise is not,
    // in content coordinates (the container) and in window coordinates (the probe) alike.
    if shown > containing.height / 2 + tolerance || shown > (bottomY - rulerY) / 2 + tolerance {
      return (containing, containing.minY - rulerY)
    }
    let area = ProbeViewport(minY: rulerY, maxY: bottomY)
    let next = sorted[(index + 1)...].first { area.isVisible(minY: $0.minY, height: $0.height) }
    let anchor = next ?? containing
    return (anchor, anchor.minY - rulerY)
  }

  /// `topAnchor(rows:rulerY:bottomY:)` with the viewport's top as the ruler.
  public static func topAnchor(rows: [RowFrame], viewport: ProbeViewport) -> (frame: RowFrame, offset: Double)? {
    topAnchor(rows: rows, rulerY: viewport.minY, bottomY: viewport.maxY)
  }

  /// The secondary anchor: the first row whose top is at or below the viewport's middle (same tolerance).
  public static func midAnchor(rows: [RowFrame], viewport: ProbeViewport) -> RowFrame? {
    let middle = (viewport.minY + viewport.maxY) / 2
    let tolerance = ProbeViewport.visibilityTolerance
    return rows.filter { $0.height > 0 && $0.minY >= middle - tolerance && $0.minY < viewport.maxY }
      .min { $0.minY < $1.minY }
  }

  /// The secondary anchor of a phase that holds two anchors: `midAnchor`, else the lowest row whose top
  /// is inside the viewport, else (one tall top anchor fills the viewport) the other visible row that
  /// overlaps the viewport most; never the top anchor. `nil` when no other row is visible.
  public static func secondaryAnchor(
    rows: [RowFrame], viewport: ProbeViewport, excluding topID: TimelineRowID?
  ) -> RowFrame? {
    let others = rows.filter { $0.rowID != topID && $0.height > 0 }
    if let mid = midAnchor(rows: others, viewport: viewport) { return mid }
    if let lowest = others.filter({ $0.minY >= viewport.minY && $0.minY < viewport.maxY }).max(by: { $0.minY < $1.minY }
    ) {
      return lowest
    }
    let overlap = { (row: RowFrame) in min(row.minY + row.height, viewport.maxY) - max(row.minY, viewport.minY) }
    return others.filter { viewport.isVisible(minY: $0.minY, height: $0.height) }.max { overlap($0) < overlap($1) }
  }
}

/// Which end of its range a load row loads, by where it is when tapped (the owner's half-screen rule, decision 0002
/// "Gap load"): the end next to the posts above it (`newer`) or the end next to the posts below it (`older`).
public enum LoadEnd: String, Hashable, Sendable, Codable {
  case newer
  case older

  /// The end a tap on a load row loads: `older` when the row's midpoint is strictly above the middle of the viewport
  /// (the area between the insets), else `newer`; a row exactly at the middle loads the newer end. Both are layout
  /// points compared once, with no tolerance: the container, the simulation and the strict checker (through
  /// `spike-rejudge`) compare the same doubles and agree to the bit.
  public static func at(row: RowFrame, viewport: ProbeViewport) -> LoadEnd {
    let rowMiddle = (row.minY + (row.minY + row.height)) / 2
    return rowMiddle < (viewport.minY + viewport.maxY) / 2 ? .older : .newer
  }
}

/// Visible region of the list in window coordinates (same for all implementations).
public struct ProbeViewport: Hashable, Sendable, Codable {
  public let minY: Double
  public let maxY: Double

  public init(minY: Double, maxY: Double) {
    self.minY = minY
    self.maxY = maxY
  }

  /// Points a rect must overlap the viewport by to count as visible: absorbs floating-point noise of
  /// presentation geometry (a row edge at 115.99999999985 against a viewport edge at 116), far below the
  /// 1 pt threshold. The probe's anchor selection and the evaluator's validation both use `isVisible`.
  public static let visibilityTolerance = 0.01

  /// A rect is visible when its interval overlaps the viewport's by more than `visibilityTolerance`
  /// (a zero-height or sub-tolerance rect is never visible).
  public func isVisible(minY rectMinY: Double, height: Double) -> Bool {
    min(maxY, rectMinY + height) - max(minY, rectMinY) > Self.visibilityTolerance
  }
}
