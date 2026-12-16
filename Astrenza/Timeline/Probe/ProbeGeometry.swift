import QuartzCore
import TimelineSources
import TimelineSpikeKit
import UIKit

/// Geometry the anchor probe reads. Positions always come from presentation layers converted up to
/// the window's presentation layer, never from a scroll view's `contentOffset`, so the probe measures
/// what was committed for display and works the same for every list implementation.
///
/// A marker counts only where it can be on screen: its frame is clipped by every ancestor that clips
/// (`clipsToBounds`, for example the scroll view), and a marker whose clipped frame is empty (a view
/// parked outside the scroll view, a cell in a reuse pool) is ignored. "Visible" additionally means
/// that the clipped frame overlaps the viewport.
@MainActor
enum ProbeGeometry {
  /// The view's bounds in window coordinates, from the presentation tree. `nil` until the layer and
  /// the window layer have been committed at least once.
  static func presentationFrame(of view: UIView, in window: UIWindow) -> CGRect? {
    guard let layer = view.layer.presentation(), let windowLayer = window.layer.presentation() else { return nil }
    return layer.convert(layer.bounds, to: windowLayer)
  }

  /// The same frame from the model tree. Diagnostics only.
  static func modelFrame(of view: UIView, in window: UIWindow) -> CGRect {
    view.convert(view.bounds, to: window)
  }

  /// `true` when the view or an ancestor is hidden or fully transparent (for example a cell parked in
  /// a reuse pool). Such markers are not on screen and never count as the anchor.
  static func isEffectivelyHidden(_ view: UIView) -> Bool {
    var current: UIView? = view
    while let candidate = current {
      if candidate.isHidden || candidate.alpha < 0.01 { return true }
      current = candidate.superview
    }
    return false
  }

  /// The part of `frame` (window coordinates) left after clipping by every clipping ancestor of `view`.
  static func clipped(_ frame: CGRect, of view: UIView, in window: UIWindow) -> CGRect {
    var result = frame
    var ancestor = view.superview
    while let current = ancestor, !result.isNull {
      if current.clipsToBounds, let bounds = presentationFrame(of: current, in: window) {
        result = result.intersection(bounds)
      }
      ancestor = current.superview
    }
    return result.intersection(window.bounds)
  }

  /// One marker as the probe sees it.
  struct MarkerFrame {
    let marker: TimelineRowMarkerView
    /// Unclipped presentation frame (the row's geometry).
    let frame: CGRect
    /// The frame after clipping; not empty.
    let clipped: CGRect
  }

  /// Shown markers of a row that can be on screen (non-empty clipped frame).
  static func onScreen(_ rowID: TimelineRowID, in window: UIWindow) -> [MarkerFrame] {
    TimelineRowMarkerRegistry.shared.markers(for: rowID).compactMap { onScreen($0, in: window) }
  }

  static func onScreen(_ marker: TimelineRowMarkerView, in window: UIWindow) -> MarkerFrame? {
    guard marker.window === window, !isEffectivelyHidden(marker), let frame = presentationFrame(of: marker, in: window)
    else { return nil }
    let clipped = clipped(frame, of: marker, in: window)
    guard !clipped.isNull, clipped.height > 0.01 || frame.height <= 0.01 else { return nil }
    return MarkerFrame(marker: marker, frame: frame, clipped: clipped)
  }

  /// Markers of a row that are in `window`, not hidden and on screen.
  static func shownMarkers(for rowID: TimelineRowID, in window: UIWindow) -> [TimelineRowMarkerView] {
    onScreen(rowID, in: window).map(\.marker)
  }

  /// The evaluator's visibility rule (`ProbeViewport.isVisible`), so selection and validation agree.
  static func isVisible(_ clipped: CGRect, viewport: TimelineViewport) -> Bool {
    viewport.probeViewport.isVisible(minY: Double(clipped.minY), height: Double(clipped.height))
  }

  /// Frames of every row whose marker is visible in the viewport, for anchor picking.
  static func rowFrames(in window: UIWindow, viewport: TimelineViewport) -> [RowFrame] {
    TimelineRowMarkerRegistry.shared.allMarkers.compactMap { marker in
      guard let shown = onScreen(marker, in: window), isVisible(shown.clipped, viewport: viewport) else { return nil }
      return RowFrame(rowID: marker.rowID, minY: Double(shown.frame.minY), height: Double(shown.frame.height))
    }
  }

  /// Every on-screen row with its visibility, sorted by position (bridges and restore content).
  static func rowObservations(
    in window: UIWindow, viewport: TimelineViewport, order: (TimelineRowID) -> Int?
  ) -> [RowObservation] {
    var byRow: [TimelineRowID: [MarkerFrame]] = [:]
    for marker in TimelineRowMarkerRegistry.shared.allMarkers {
      if let shown = onScreen(marker, in: window) { byRow[marker.rowID, default: []].append(shown) }
    }
    var rows: [RowObservation] = []
    for (rowID, frames) in byRow {
      // Duplicates on screen are all reported: the evaluator judges each.
      for shown in frames {
        rows.append(
          RowObservation(
            rowID: rowID, minY: Double(shown.frame.minY), height: Double(shown.frame.height), order: order(rowID),
            visible: isVisible(shown.clipped, viewport: viewport)))
      }
    }
    return rows.sorted { ($0.minY, $0.rowID.rawValue) < ($1.minY, $1.rowID.rawValue) }
  }

  /// Where the row's marker is: the raw (unclipped) position, and whether clipping hides it although the
  /// raw rect overlaps the viewport. Only on-screen markers count; with more than one (cell reuse, a view
  /// kept alive), the visible ones win, and among them the one farthest from `reference` is reported, so
  /// duplicates can never hide a jump.
  static func observe(
    _ rowID: TimelineRowID, in window: UIWindow, viewport: TimelineViewport, reference: Double?
  ) -> AnchorObservation {
    let shown = onScreen(rowID, in: window)
    guard !shown.isEmpty else { return .missing(rowID) }
    let visible = shown.filter { isVisible($0.clipped, viewport: viewport) }
    let candidates = visible.isEmpty ? shown : visible
    let chosen =
      reference.flatMap { reference in
        candidates.max { abs(Double($0.frame.minY) - reference) < abs(Double($1.frame.minY) - reference) }
      } ?? candidates[0]
    return AnchorObservation(
      rowID: rowID, minY: Double(chosen.frame.minY), height: Double(chosen.frame.height),
      hiddenByClipping: visible.isEmpty)
  }

  /// The scroll view that hosts the list: the nearest scroll view ancestor of the timeline markers, the
  /// one hosting the most markers visible in the viewport (so a scroll view inside a row, or one elsewhere
  /// on screen, never counts). Used only to observe the list's pan gesture recognizer, to tell whether the
  /// list is at rest, and for fault injection; the probe never moves the list through it.
  static func listScrollView(in window: UIWindow, viewport: TimelineViewport) -> UIScrollView? {
    var counts: [ObjectIdentifier: (view: UIScrollView, count: Int)] = [:]
    for marker in TimelineRowMarkerRegistry.shared.allMarkers {
      guard let shown = onScreen(marker, in: window), isVisible(shown.clipped, viewport: viewport) else { continue }
      var ancestor = marker.superview
      while let current = ancestor, !(current is UIScrollView) { ancestor = current.superview }
      guard let scrollView = ancestor as? UIScrollView else { continue }
      counts[ObjectIdentifier(scrollView), default: (scrollView, 0)].count += 1
    }
    return counts.values.max { $0.count < $1.count }?.view
  }
}

extension TimelineViewport {
  var probeViewport: ProbeViewport {
    ProbeViewport(minY: Double(minY), maxY: Double(maxY))
  }
}
