import NostrKit
import SwiftUI
import TimelineSources

/// A muted post where it keeps its place (docs/spec.md, "Mutes": a conversation, a muted person's own profile): one line
/// of a fixed height, the same for every post. A tap shows the post, a declared height change of the row.
struct HomeMutedRow: View {
  let row: EventID
  @ScaledMetric(relativeTo: .body) private var height = TimelineLayoutPolicy.avatarSize
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    Button {
      actions.perform(.revealPost(row))
    } label: {
      HStack(spacing: 10) {
        Image(systemName: "speaker.slash")
          .frame(width: height, height: height)
          .background(Color(.secondarySystemBackground), in: .circle)
        Text("Muted")
        Spacer(minLength: 4)
        Text("Show").fontWeight(.semibold).foregroundStyle(.tint)
      }
      .font(.subheadline)
      .foregroundStyle(.secondary)
      .lineLimit(1)
      .frame(height: height)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityHint("Shows the post")
    .accessibilityIdentifier("row.muted")
  }
}
