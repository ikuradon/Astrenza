import SwiftUI

/// The unread badge (UX-2, decision 0002 "Unread badge"): "↑ N" at the top right, N being the posts above the newest
/// post read (`TimelineSource.unreadCount`), up to 999, then "↑ 999+". Past 999 the count can come from a capped count
/// of the store (a span of 1,000 or more), so no number past it is shown, also to VoiceOver. Tapping it jumps to the
/// newest post. The count falls as the user reads up.
/// It comes from the same count as the pill's "N new", which counts the posts among them that arrived since the pill
/// was last tapped: while the pill shows new posts the badge stays hidden (both would count the same posts, side by
/// side), and once the pill is tapped the badge shows every unread post. Like the pill it is an overlay that changes no
/// layout and moves no row, and it hides while the user scrolls the list down.
struct TimelineUnreadBadge: View {
  let unread: Int
  let hidden: Bool
  let action: () -> Void

  var body: some View {
    if unread != 0 {
      Button(action: action) {
        Text(Self.title(unread))
          .font(.footnote.weight(.semibold))
          .monospacedDigit()
          .lineLimit(1)
          .padding(.horizontal, 12)
          .padding(.vertical, 6)
          .background(.regularMaterial, in: Capsule())
          .foregroundStyle(.tint)
          .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
      }
      .buttonStyle(.plain)
      .padding(.top, 8)
      .padding(.trailing, 12)
      .opacity(hidden ? 0 : 1)
      .allowsHitTesting(!hidden)
      .animation(.easeInOut(duration: 0.2), value: hidden)
      .accessibilityIdentifier("timeline.unreadBadge")
      .accessibilityLabel(Self.accessibilityLabel(unread))
      .accessibilityHint("Jumps to the newest post")
      .accessibilityHidden(hidden)
    }
  }

  /// The most the badge names; above it, "999+" (the source keeps the exact count).
  static let shownCap = 999

  /// The count as the badge names it: the number up to 999, then "999+".
  static func shownNumber(_ count: Int) -> String { count > shownCap ? "999+" : "\(count)" }

  /// "↑ N", or "↑ 999+".
  static func title(_ count: Int) -> String { "↑ \(shownNumber(count))" }

  /// "N unread", or "999+ unread".
  static func accessibilityLabel(_ count: Int) -> String { String(localized: "\(shownNumber(count)) unread") }

  /// The badge's count on screen: hidden (zero) while the pill shows new posts.
  static func shownCount(unread: Int, new: Int) -> Int { new > 0 ? 0 : unread }
}
