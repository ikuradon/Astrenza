import SwiftUI
import TimelineSpikeKit
import UIKit

/// A full-row background view that registers the row id with `TimelineRowMarkerRegistry`, so the
/// anchor probe can read the row's frame from presentation layers. It draws nothing and takes no touches.
struct TimelineRowMarker: UIViewRepresentable {
  let rowID: TimelineRowID

  func makeUIView(context: Context) -> TimelineRowMarkerView {
    TimelineRowMarkerView(rowID: rowID)
  }

  func updateUIView(_ view: TimelineRowMarkerView, context: Context) {
    view.rowID = rowID
  }
}

/// The marker's backing view. Registered while it is in a window.
final class TimelineRowMarkerView: UIView {
  var rowID: TimelineRowID {
    didSet {
      guard oldValue != rowID, window != nil else { return }
      TimelineRowMarkerRegistry.shared.unregister(self, rowID: oldValue)
      TimelineRowMarkerRegistry.shared.register(self)
    }
  }

  init(rowID: TimelineRowID) {
    self.rowID = rowID
    super.init(frame: .zero)
    isUserInteractionEnabled = false
    isAccessibilityElement = false
    backgroundColor = .clear
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window == nil {
      TimelineRowMarkerRegistry.shared.unregister(self, rowID: rowID)
    } else {
      TimelineRowMarkerRegistry.shared.register(self)
    }
  }
}

/// Live markers by row id. More than one marker can exist for a row for a moment (cell reuse,
/// SwiftUI keeping a view alive); the probe uses the ones attached to its window.
@MainActor
final class TimelineRowMarkerRegistry {
  static let shared = TimelineRowMarkerRegistry()

  private var markers: [TimelineRowID: [WeakMarker]] = [:]

  private struct WeakMarker {
    weak var view: TimelineRowMarkerView?
  }

  func register(_ view: TimelineRowMarkerView) {
    var list = markers[view.rowID, default: []].filter { $0.view != nil && $0.view !== view }
    list.append(WeakMarker(view: view))
    markers[view.rowID] = list
  }

  func unregister(_ view: TimelineRowMarkerView, rowID: TimelineRowID) {
    let list = markers[rowID, default: []].filter { $0.view != nil && $0.view !== view }
    markers[rowID] = list.isEmpty ? nil : list
  }

  /// Markers of a row that are currently in a window.
  func markers(for rowID: TimelineRowID) -> [TimelineRowMarkerView] {
    markers[rowID, default: []].compactMap(\.view).filter { $0.window != nil }
  }

  /// All markers currently in a window.
  var allMarkers: [TimelineRowMarkerView] {
    markers.values.flatMap { $0.compactMap(\.view) }.filter { $0.window != nil }
  }
}
