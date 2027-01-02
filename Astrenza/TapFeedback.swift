import AstrenzaDesign
import SwiftUI

/// What the finger feels of the app (docs/spec.md, "Gestures and feedback").
enum Haptics: String, CaseIterable {
  case none
  /// A reaction, a swipe or a pull that is far enough, and what was done from another account.
  case gestures
  /// Those, and every button of the app's own kinds (`ButtonKind`).
  case buttons

  /// Before there was a choice it was a switch.
  init?(stored: Any?) {
    switch stored {
    case let word as String: self.init(rawValue: word)
    case let isOn as Bool: self = isOn ? .gestures : .none
    default: return nil
    }
  }

  /// The package's buttons ask it at each tap.
  @MainActor static func reachButtons() { ButtonKind.isFelt = { AppPreferences.shared.haptics == .buttons } }
}

extension View {
  /// The light tap the phone gives back for a reaction. `ofButton`: when every button is felt, that one is already.
  func tapFeedback(_ taps: Int, ofButton: Bool = true) -> some View {
    sensoryFeedback(trigger: taps) { _, _ in
      switch AppPreferences.shared.haptics {
      case .none: nil
      case .gestures: .impact(weight: .light)
      case .buttons: ofButton ? nil : .impact(weight: .light)
      }
    }
  }
}
