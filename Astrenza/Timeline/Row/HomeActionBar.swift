import SwiftUI

/// The action buttons under a post: reply, repost, react, zap, share (docs/spec.md, "A post in a list"). A fixed height
/// from the first frame. They do nothing yet and are disabled, which VoiceOver reads as dimmed; a style of their own
/// keeps the system's dimming off them, so they look like the quiet buttons they will be.
struct HomeActionBar: View {
  @ScaledMetric(relativeTo: .footnote) private var height = TimelineLayoutPolicy.postActionBarHeight

  private static let actions: [(name: LocalizedStringKey, symbol: String)] = [
    ("Reply", "bubble.left"), ("Repost", "arrow.2.squarepath"), ("React", "heart"), ("Zap", "bolt"),
  ]

  var body: some View {
    HStack(spacing: 0) {
      ForEach(Self.actions, id: \.symbol) { action in
        button(action.name, action.symbol).frame(maxWidth: .infinity, alignment: .leading)
      }
      // At the column's end, below the post's time.
      button("Share", "square.and.arrow.up", alignment: .trailing)
    }
    .buttonStyle(QuietButtonStyle())
    .disabled(true)
    // Larger symbols would only widen the gaps between the icons and the text above them.
    .font(.system(size: 15))
    .imageScale(.medium)
    .foregroundStyle(.secondary)
    .frame(height: height)
  }

  private func button(_ name: LocalizedStringKey, _ symbol: String, alignment: Alignment = .leading) -> some View {
    Button {
    } label: {
      Image(systemName: symbol)
        .frame(minWidth: 44, minHeight: height, alignment: alignment)
        .contentShape(Rectangle())
    }
    .accessibilityLabel(Text(name))
    .accessibilityHint("Not available yet")
    .accessibilityIdentifier("row.action.\(symbol)")
  }
}

private struct QuietButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View { configuration.label }
}
