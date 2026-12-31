import Foundation
import Testing

@testable import Astrenza

/// iOS' Low Power Mode, followed while the app runs (docs/spec.md, "Low Power Mode").
@MainActor
@Suite(.hangCap)
struct LowPowerTests {
  /// An account's sync hears of each change, and of nothing else.
  @Test func anAccountsSyncHearsOfEachChange() async {
    var isOn = false
    let power = LowPower { isOn }
    let sync = FakeSync()
    let follows = power.follow(for: sync)
    defer { follows.cancel() }
    // It listens from its first step on.
    try? await Task.sleep(for: .milliseconds(100))
    power.look()
    #expect(!power.isOn)
    isOn = true
    power.look()
    power.look()
    #expect(power.isOn)
    await eventually { await sync.calls == ["power"] }
    isOn = false
    // As iOS tells it, on any thread.
    await Task.detached { NotificationCenter.default.post(name: .NSProcessInfoPowerStateDidChange, object: nil) }.value
    await eventually { await sync.calls == ["power", "power"] }
    #expect(!power.isOn)
  }
}
