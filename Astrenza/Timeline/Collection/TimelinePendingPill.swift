import SwiftUI
import TimelineSources

/// The new and waiting posts pill (owner's M2b-0u look, decision 0002): one pill at the top centre, "N new" for
/// posts inserted above the reading position, plus "· N waiting" while late inserts and removals wait under rule
/// R11, with up to three avatars of the new posts' authors. It hides while the user scrolls the list down. An
/// overlay: it changes no layout and moves no row. Tapping it calls `action` (everything waiting applies, and the
/// post being read does not move).
struct TimelinePendingPill: View {
  let newCount: Int
  let waitingCount: Int
  /// Authors of the new posts, newest first (at most three are shown).
  let authors: [TimelineAuthorIdentity]
  let hidden: Bool
  let action: () -> Void

  var body: some View {
    if newCount > 0 || waitingCount > 0 {
      Button(action: action) {
        HStack(spacing: 8) {
          avatars
          Text(title)
            .font(.footnote.weight(.semibold))
            .lineLimit(1)
        }
        .padding(.leading, authors.isEmpty ? 14 : 6)
        .padding(.trailing, 14)
        .padding(.vertical, 6)
        .background(.tint, in: Capsule())
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
      }
      .buttonStyle(.plain)
      .padding(.top, 8)
      .opacity(hidden ? 0 : 1)
      .allowsHitTesting(!hidden)
      .animation(.easeInOut(duration: 0.2), value: hidden)
      .accessibilityIdentifier("timeline.pendingIndicator")
      .accessibilityLabel(title)
      .accessibilityHidden(hidden)
    }
  }

  private var avatars: some View {
    HStack(spacing: -6) {
      ForEach(Array(authors.prefix(TimelineAuthorIdentity.maximumNewPostAuthors).enumerated()), id: \.offset) {
        _, author in
        Circle()
          .fill(author.placeholderColor)
          .frame(width: 22, height: 22)
          .overlay(Circle().stroke(.white, lineWidth: 1.5))
      }
    }
    .accessibilityHidden(true)
  }

  var title: String {
    Self.title(newCount: newCount, waitingCount: waitingCount)
  }

  /// "N new", "N new · N waiting" or "N waiting".
  static func title(newCount: Int, waitingCount: Int) -> String {
    [newCount > 0 ? "\(newCount) new" : nil, waitingCount > 0 ? "\(waitingCount) waiting" : nil]
      .compactMap { $0 }.joined(separator: " · ")
  }
}
