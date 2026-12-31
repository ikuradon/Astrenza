import UIKit

/// Keeps the screen on while a scene goes on (docs/spec.md, "Chill mode"), but neither in Low Power Mode nor with less
/// than a fifth of the battery left. It is given back by `end()`, and by whoever drops it.
@MainActor
final class ScreenAwake {
  /// The phone, as far as this goes.
  struct Phone {
    var battery: @MainActor () -> Float
    var savesPower: @MainActor () -> Bool
    var watchesBattery: @MainActor (Bool) -> Void
    var staysOn: @MainActor (Bool) -> Void

    @MainActor static var real: Phone {
      Phone(
        battery: { UIDevice.current.batteryLevel }, savesPower: { LowPower.shared.isOn },
        watchesBattery: { UIDevice.current.isBatteryMonitoringEnabled = $0 },
        staysOn: { UIApplication.shared.isIdleTimerDisabled = $0 })
    }
  }

  private static let least: Float = 0.2

  private let phone: Phone
  private var isAsked = false
  private var isOn = false

  init(_ phone: Phone = .real) { self.phone = phone }

  isolated deinit { end() }

  func begin() {
    guard !isAsked else { return }
    isAsked = true
    phone.watchesBattery(true)
    look()
  }

  /// Looks again: the battery empties meanwhile. What iOS does not know is below nothing.
  func look() {
    guard isAsked else { return }
    let level = phone.battery()
    set(!phone.savesPower() && (level < 0 || level >= Self.least))
  }

  func end() {
    guard isAsked else { return }
    isAsked = false
    set(false)
    phone.watchesBattery(false)
  }

  private func set(_ isOn: Bool) {
    guard self.isOn != isOn else { return }
    self.isOn = isOn
    phone.staysOn(isOn)
  }
}
