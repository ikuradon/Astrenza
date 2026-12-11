import Foundation
import QuartzCore
import UIKit

/// Opt-in event log of the collection timeline (`-TimelineCollectionDiagnostics YES`), for explaining a
/// probe sample: every batch, compensation, measurement and scroll callback with the display-link time
/// of the store's latest tick. Written to `Documents/collection-diagnostics-<name>-<n>.json` (the source's
/// `diagnosticsName`: the synthetic seed, or the real timeline's name) when the
/// list goes away. Off by default; nothing is recorded without the argument.
@MainActor
final class CollectionDiagnostics {
  struct Event: Encodable {
    /// Display-link timestamp of the store's latest tick (the probe's sample timestamps use the same clock).
    let frame: Double
    /// Wall time of the event (`CACurrentMediaTime`).
    let time: Double
    let kind: String
    let offsetY: Double
    let tracking: Bool
    let decelerating: Bool
    var delta: Double?
    var rows: [String]?
    var detail: String?
  }

  /// Debug builds only (decision 0002: debug builds keep the jump log).
  static func fromLaunchArguments(_ defaults: UserDefaults = .standard) -> CollectionDiagnostics? {
    #if DEBUG
      defaults.bool(forKey: "TimelineCollectionDiagnostics") ? CollectionDiagnostics() : nil
    #else
      nil
    #endif
  }

  private var events: [Event] = []
  private static var written = 0

  func record(
    _ kind: String, frame: Double, scrollView: UIScrollView?, delta: Double? = nil, rows: [String]? = nil,
    detail: String? = nil
  ) {
    events.append(
      Event(
        frame: frame, time: CACurrentMediaTime(), kind: kind, offsetY: Double(scrollView?.contentOffset.y ?? 0),
        tracking: scrollView?.isTracking ?? false, decelerating: scrollView?.isDecelerating ?? false, delta: delta,
        rows: rows, detail: detail))
  }

  func write(name: String) {
    guard !events.isEmpty,
      let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
      let data = try? JSONEncoder().encode(events)
    else { return }
    Self.written += 1
    try? data.write(to: directory.appending(path: "collection-diagnostics-\(name)-\(Self.written).json"))
    events.removeAll()
  }
}
