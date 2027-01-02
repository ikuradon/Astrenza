import Foundation
import Testing

@testable import Astrenza

/// When iOS is asked to wake the app (docs/spec.md, "Notifications").
@MainActor
struct AlertScheduleTests {
  @MainActor private final class Asked {
    var log: [String] = []
    var schedule: AlertSchedule {
      AlertSchedule(request: { self.log.append("request") }, cancel: { self.log.append("cancel") })
    }
  }

  private let asked = Asked()

  private func alerts() -> Alerts {
    Alerts(
      backend: FixtureAccountBackend(confirmed: false), center: FakeAlertCenter(), schedule: asked.schedule,
      isInFront: { false })
  }

  /// Info.plist must permit the task the app names, or iOS never starts it.
  @Test func thePlistPermitsTheTask() throws {
    let permitted = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String]
    #expect(permitted == [AlertSchedule.identifier])
    #expect(
      Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String] == ["fetch", "remote-notification"])
  }

  @Test func iOSIsAskedWhenTheAppIsLeftAndAtTheBeginningOfEachLook() async {
    let alerts = alerts()
    await alerts.appLeft()
    #expect(asked.log.isEmpty, "nothing was chosen")
    await alerts.choose(.wake)
    await alerts.appLeft()
    await alerts.wake()
    #expect(asked.log == ["request", "request"])
    await alerts.choose(.off)
    await alerts.appLeft()
    // One that iOS started before it heard of it.
    await alerts.wake()
    #expect(asked.log == ["request", "request", "cancel", "cancel"])
  }

  /// Before the first unlock nothing can be read: the look that finds nothing out must not be the last one.
  @Test func aLookThatCannotReadWhatWasChosenAsksForTheNext() async {
    await alerts().wake()
    #expect(asked.log == ["request"])
  }
}
