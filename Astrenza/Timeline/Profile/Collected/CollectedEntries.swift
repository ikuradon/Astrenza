import HomeTimeline
import SwiftUI
import TimelineSources

/// On the account's own profile: the posts it bookmarked and those it reacted to, which nobody else's profile offers.
/// Beside each other, and below each other at the largest text sizes.
struct CollectedEntries: View {
  @Environment(\.timelineRowActions) private var actions
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @ScaledMetric(relativeTo: .subheadline) private var height = TimelineLayoutPolicy.profileEntryHeight

  var body: some View {
    let layout =
      dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
    layout {
      entry("Bookmarks", symbol: "bookmark", to: .collected(.bookmarks), identifier: "profile.bookmarks")
      entry("Reactions", symbol: "heart", to: .collected(.reactions), identifier: "profile.reactions")
    }
    .font(.subheadline.weight(.medium))
    .buttonStyle(.plain)
  }

  private func entry(
    _ title: LocalizedStringKey, symbol: String, to page: ProfilePage, identifier: String
  ) -> some View {
    Button {
      actions.perform(.showPage(page))
    } label: {
      Label(title, systemImage: symbol)
        .lineLimit(1)
        .minimumScaleFactor(0.85)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 8))
        .contentShape(.rect)
    }
    .accessibilityIdentifier(identifier)
  }
}
