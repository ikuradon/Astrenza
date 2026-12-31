import Foundation
import Observation
import UIKit

/// iOS' Low Power Mode, for the whole app and while it runs (docs/spec.md, "Low Power Mode"). Whatever the app does less
/// of then asks here, and nothing it means is written into a setting: it is over as soon as the mode is.
@MainActor @Observable
final class LowPower {
  static let shared = LowPower()

  /// Posted on the main actor after `isOn` changed. iOS posts its own on any thread.
  nonisolated static let changed = Notification.Name("LowPowerChanged")

  private(set) var isOn: Bool
  @ObservationIgnored private let read: () -> Bool
  @ObservationIgnored private var changes: [Task<Void, Never>] = []

  init(read: @escaping () -> Bool = LowPower.system) {
    self.read = read
    isOn = read()
    // iOS says when it changes, but not to an app that is asleep.
    changes = [.NSProcessInfoPowerStateDidChange, UIApplication.didBecomeActiveNotification].map { name in
      Task { [weak self] in
        for await _ in NotificationCenter.default.notifications(named: name).map({ _ in () }) { self?.look() }
      }
    }
  }

  isolated deinit { for task in changes { task.cancel() } }

  /// Looks whether it is on now.
  func look() {
    guard isOn != read() else { return }
    isOn.toggle()
    NotificationCenter.default.post(name: Self.changed, object: self)
  }

  /// Tells `sync` of every change, until the task is cancelled. At its start a sync looks for itself.
  func follow(for sync: any AccountSync) -> Task<Void, Never> {
    Task {
      for await _ in NotificationCenter.default.notifications(named: Self.changed, object: self).map({ _ in () }) {
        await sync.powerModeChanged()
      }
    }
  }

  nonisolated private static func system() -> Bool {
    #if DEBUG
      if let named = UserDefaults.standard.object(forKey: "AstrenzaLowPower") as? String { return named == "YES" }
    #endif
    return ProcessInfo.processInfo.isLowPowerModeEnabled
  }
}

/// Whether what moves only to please stands still: the planet, the drawings of a pull and the small surprises. With
/// "Reduce Motion", and in Low Power Mode. What moves to say something goes by "Reduce Motion" alone.
@MainActor
enum Stillness {
  static var isOn: Bool { UIAccessibility.isReduceMotionEnabled || LowPower.shared.isOn }
}
