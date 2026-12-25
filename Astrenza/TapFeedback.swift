import SwiftUI

extension View {
  /// The light tap the phone gives back when a button was tapped, unless "Haptics" is off in the settings.
  func tapFeedback(_ taps: Int) -> some View {
    sensoryFeedback(trigger: taps) { _, _ in AppPreferences.shared.haptics ? .impact(weight: .light) : nil }
  }
}
