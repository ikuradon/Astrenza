import QuartzCore
import TimelineSpikeKit
import UIKit

/// Geometry the anchor probe reads. Positions always come from presentation layers converted up to
/// the window's presentation layer, never from a scroll view's `contentOffset`, so the probe measures
/// what was committed for display and works the same for every list implementation.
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

  /// Markers of a row that are in `window` and not hidden.
  static func shownMarkers(for rowID: TimelineRowID, in window: UIWindow) -> [TimelineRowMarkerView] {
    TimelineRowMarkerRegistry.shared.markers(for: rowID).filter { $0.window === window && !isEffectivelyHidden($0) }
  }

  /// Frames of every shown row marker, for anchor picking.
  static func rowFrames(in window: UIWindow) -> [RowFrame] {
    TimelineRowMarkerRegistry.shared.allMarkers.compactMap { marker in
      guard marker.window === window, !isEffectivelyHidden(marker),
        let frame = presentationFrame(of: marker, in: window)
      else { return nil }
      return RowFrame(rowID: marker.rowID, minY: Double(frame.minY), height: Double(frame.height))
    }
  }

  /// Where the row's marker is. With more than one shown marker for the row (cell reuse, a view
  /// kept alive), the one farthest from `reference` is reported, so duplicates can never hide a jump.
  static func observe(_ rowID: TimelineRowID, in window: UIWindow, reference: Double?) -> AnchorObservation {
    let frames = shownMarkers(for: rowID, in: window).compactMap { presentationFrame(of: $0, in: window) }
    guard !frames.isEmpty else { return .missing(rowID) }
    let chosen =
      reference.flatMap { reference in
        frames.max { abs(Double($0.minY) - reference) < abs(Double($1.minY) - reference) }
      } ?? frames[0]
    return AnchorObservation(rowID: rowID, minY: Double(chosen.minY), height: Double(chosen.height))
  }

  /// The scroll view that hosts the list: among visible, scroll-enabled scroll views whose window frame
  /// contains the viewport's centre, the one with the tallest content. Works for SwiftUI `ScrollView`
  /// and `List` (both backed by `UIScrollView` subclasses) and for `UICollectionView`.
  static func listScrollView(in window: UIWindow, viewport: TimelineViewport) -> UIScrollView? {
    let centre = CGPoint(x: window.bounds.midX, y: (viewport.minY + viewport.maxY) / 2)
    var best: UIScrollView?
    var stack: [UIView] = [window]
    while let view = stack.popLast() {
      if let scrollView = view as? UIScrollView, scrollView.isScrollEnabled, !isEffectivelyHidden(scrollView),
        scrollView.convert(scrollView.bounds, to: window).contains(centre),
        scrollView.contentSize.height > (best?.contentSize.height ?? 0)
      {
        best = scrollView
      }
      stack.append(contentsOf: view.subviews)
    }
    return best
  }
}
