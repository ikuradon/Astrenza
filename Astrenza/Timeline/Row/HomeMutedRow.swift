import HomeTimeline
import NostrKit
import SwiftUI
import TimelineSources

/// A muted post where it keeps its place (docs/spec.md, "Mutes": a conversation, a muted person's own profile), or one
/// that looks like spam ("Search and hashtags"): one line of a fixed height, the same for every post, that says why. A
/// tap shows the post, a declared height change of the row.
struct HomeMutedRow: View {
  let row: EventID
  let mute: HomeMute
  @ScaledMetric(relativeTo: .body) private var height = TimelineLayoutPolicy.avatarSize
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    Button {
      actions.perform(.revealPost(row))
    } label: {
      HStack(spacing: 10) {
        Image(systemName: reason.symbol)
          .frame(width: height, height: height)
          .background(Color(.secondarySystemBackground), in: .circle)
        // At a large text size the reason takes a second line. At the largest ones it would be cut off there too: the
        // text stops growing before.
        Text(reason.text).lineLimit(2).minimumScaleFactor(0.6)
        Spacer(minLength: 4)
        Text("Show").fontWeight(.semibold).foregroundStyle(.tint).lineLimit(1).fixedSize()
      }
      .font(.subheadline)
      .dynamicTypeSize(...DynamicTypeSize.accessibility3)
      .foregroundStyle(.secondary)
      .frame(height: height)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityHint("Shows the post")
    .accessibilityIdentifier(mute == .collapsed ? "row.muted" : "row.folded")
  }

  private var reason: (text: LocalizedStringKey, symbol: String) {
    switch mute {
    case .folded(.manyHashtags): ("Many hashtags", "number")
    case .folded(.repeatedText): ("Repeated text", "square.on.square")
    case .folded(.manyPosts): ("Many posts", "person.wave.2")
    case .none, .dimmed, .collapsed, .revealed: ("Muted", "speaker.slash")
    }
  }
}
