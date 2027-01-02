import AstrenzaDesign
import SwiftUI
import UIKit

/// The one pill above the list (spec H7, decision 0002 "Unread badge"): "↑ N" at the top right, N being every unread post
/// above the reader, posts that just arrived included (`TimelineSource.unreadCount`), up to 999, then "↑ 999+". Past 999
/// the count can come from a capped count of the store (a span of 1,000 or more), so no number past it is shown, also to
/// VoiceOver. The count falls as the user reads up; a tap goes to the newest post. A source that counts nothing (a
/// profile) shows no pill. An overlay: it changes no layout and moves no row, and it hides while the user scrolls the
/// list down.
struct TimelineUnreadPill: View {
  let unread: Int
  let hidden: Bool
  let action: () -> Void

  var body: some View {
    // Taken out while it hides, not only made clear: a pill that came in clear, without hit testing, let the taps through
    // to the row under it once it showed.
    ZStack {
      if unread > 0, !hidden {
        Button(action: action) {
          FloatingPill { Text(Self.title(unread)).monospacedDigit().lineLimit(1).foregroundStyle(.tint) }
            .landingPlaceOfMoon()
            .reachesForTaps()
        }
        .buttonStyle(.sign)
        .padding(.top, Space.overlay.bottom - Tap.reach)
        .padding(.trailing, Space.overlay.trailing - Tap.reach)
        .accessibilityIdentifier("timeline.unreadPill")
        .accessibilityLabel(Self.accessibilityLabel(unread))
        .accessibilityHint("Jumps to the newest post")
        .transition(.opacity)
      }
    }
    .animation(Motion.fade.animation, value: hidden)
  }

  /// How far down from the top of the list it takes taps. SwiftUI may lay out away from the main thread (`BesideButton`).
  nonisolated static func height(_ text: DynamicTypeSize) -> CGFloat {
    let size = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(text))
    let line = UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: size).lineHeight
    return (line + Space.pill.top + Space.pill.bottom + Space.overlay.bottom + Tap.reach).rounded(.up)
  }

  /// The most the pill names; above it, "999+" (the source keeps the exact count).
  static let shownCap = 999

  /// The count as the pill names it: the number up to 999, then "999+".
  static func shownNumber(_ count: Int) -> String { count > shownCap ? "999+" : "\(count)" }

  /// "↑ N", or "↑ 999+".
  static func title(_ count: Int) -> String { "↑ \(shownNumber(count))" }

  /// "N unread", or "999+ unread".
  static func accessibilityLabel(_ count: Int) -> String { String(localized: "\(shownNumber(count)) unread") }
}
