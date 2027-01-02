import Foundation
import SwiftUI

@main
struct AstrenzaApp: App {
  @UIApplicationDelegateAdaptor private var delegate: AppDelegate

  init() {
    // First of all: a start says how long it took.
    LaunchClock.begin()
    // The first frame is drawn before there is an `AppModel`, in the look chosen the last time.
    AppPreferences.shared = AppPreferences(store: UserDefaults.standard)
    Haptics.reachButtons()
  }

  var body: some Scene {
    WindowGroup {
      ContentView()
    }
    .backgroundTask(.appRefresh(AlertSchedule.identifier)) { await AppParts.alerts.wake() }
  }
}
