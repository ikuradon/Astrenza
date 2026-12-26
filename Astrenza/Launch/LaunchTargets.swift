import Observation
import SwiftUI

/// Where in Home a start ends: the moon at the count of unread posts, the user's planet at the account's picture. They
/// tell their places, and nothing is asked of them.
@MainActor @Observable
final class LaunchTargets {
  static let shared = LaunchTargets()

  /// In the window; nil: it is not there.
  @ObservationIgnored fileprivate(set) var picture: CGRect?
  @ObservationIgnored fileprivate(set) var pill: CGRect?
  /// The account's picture is still on its way there.
  var isPictureAway = false
}

extension View {
  /// The user's planet lands here.
  func landingPlaceOfOwnPlanet() -> some View { modifier(OwnPlanetPlace()) }

  /// The moon lands here.
  func landingPlaceOfMoon() -> some View {
    onGeometryChange(for: CGRect.self) {
      $0.frame(in: .global)
    } action: {
      LaunchTargets.shared.pill = $0
    }
    .onDisappear { LaunchTargets.shared.pill = nil }
  }
}

private struct OwnPlanetPlace: ViewModifier {
  func body(content: Content) -> some View {
    content
      .opacity(LaunchTargets.shared.isPictureAway ? 0 : 1)
      .onGeometryChange(for: CGRect.self) {
        $0.frame(in: .global)
      } action: {
        LaunchTargets.shared.picture = $0
      }
      .onDisappear { LaunchTargets.shared.picture = nil }
  }
}
