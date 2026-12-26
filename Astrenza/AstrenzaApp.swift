import Foundation
import SwiftUI

@main
struct AstrenzaApp: App {
  /// The first frame is drawn before there is an `AppModel`, in the look chosen the last time.
  init() { AppPreferences.shared = AppPreferences(store: UserDefaults.standard) }

  var body: some Scene {
    WindowGroup {
      ContentView()
    }
  }
}
