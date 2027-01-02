import AstrenzaDesign
import SwiftUI
import TimelineSources

/// The line above a profile's pinned post, as high as a repost's (`HomeRepostStrip`).
struct HomePinnedStrip: View {
  @ScaledMetric(relativeTo: .footnote) private var height = TimelineLayoutPolicy.repostStripHeight
  @ScaledMetric(relativeTo: .body) private var column = TimelineLayoutPolicy.avatarSize

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: "pin.fill").font(.role(.detail)).frame(width: column, alignment: .trailing)
      Text("Pinned").font(.role(.detailStrong)).lineLimit(1)
    }
    .foregroundStyle(.textSecondary)
    .frame(height: height)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Pinned")
    .accessibilityIdentifier("row.pinned")
  }
}

/// The line under it that opens the other pinned posts: there only while there are some (`HomePinLayout`).
struct HomeMorePins: View {
  let count: Int
  @ScaledMetric(relativeTo: .body) private var column = TimelineLayoutPolicy.avatarSize
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    Button {
      actions.perform(.showPage(.pins))
    } label: {
      HStack(spacing: 6) {
        Text("\(count) more pinned").lineLimit(1)
        Image(systemName: "chevron.forward").imageScale(.small)
      }
      .font(.role(.rowText))
      .foregroundStyle(.tint)
      .padding(.leading, column + 10)
      .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("row.morePins")
  }
}
