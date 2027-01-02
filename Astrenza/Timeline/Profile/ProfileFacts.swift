import AstrenzaDesign
import HomeTimeline
import SwiftUI
import TimelineSources
import ZapCore

/// The website and the lightning address of a profile, beside each other, and below each other at the largest text
/// sizes. The line is there from the first frame, whether the profile names any: nothing below it moves when one comes.
struct ProfileFacts: View {
  let header: ProfileHeader
  @Environment(\.timelineRowActions) private var actions
  @Environment(\.accountWriter) private var writer
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @ScaledMetric(relativeTo: .subheadline) private var height = TimelineLayoutPolicy.profileFactLineHeight

  var body: some View {
    let layout =
      dynamicTypeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 16))
    return Later([header.website, header.lightning]) {
      layout {
        if let website = header.website { link(to: website) }
        if let lightning = header.lightning { address(lightning) }
      }
      .font(.role(.rowText))
      .lineLimit(1)
      .buttonStyle(.quiet(.inLine))
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(
      height: dynamicTypeSize.isAccessibilitySize ? TimelineLayoutPolicy.profileLinesOfLargeText * height : height,
      alignment: .top)
  }

  private func link(to website: HomeTextRun) -> some View {
    Button {
      if let link = HomeTextLink.url(of: website).flatMap(HomeTextLink.init) { actions.follow(link) }
    } label: {
      fact(HomeRichText.label(website, names: [:]), symbol: "link")
    }
    .accessibilityIdentifier("profile.website")
  }

  /// Where a zap goes: a tap opens the zap sheet, as the button in the bar does.
  @ViewBuilder private func address(_ address: String) -> some View {
    if ZapFeature.isOn, let writer, writer.account != header.author {
      Button {
        writer.zap(header.author)
      } label: {
        fact(address, symbol: "bolt")
      }
      .accessibilityHint("Zap")
      .accessibilityIdentifier("profile.lightning")
    } else {
      fact(address, symbol: "bolt").foregroundStyle(.textSecondary).accessibilityIdentifier("profile.lightning")
    }
  }

  private func fact(_ words: String, symbol: String) -> some View {
    HStack(spacing: 4) {
      Image(systemName: symbol).imageScale(.small).accessibilityHidden(true)
      Text(verbatim: words).truncationMode(.middle)
    }
    .frame(height: height)
    .contentShape(.rect)
  }
}

/// Somebody's stored follow list names the account: on their profile, and on the card of a long press on their picture.
struct FollowsYouMark: View {
  var body: some View {
    Text("Follows you")
      .font(.role(.note))
      .foregroundStyle(.textSecondary)
      .lineLimit(1)
      .shrinks(.note)
      .padding(.horizontal, 8)
      .padding(.vertical, 3)
      .background(.control, in: .capsule)
      // It stands between the avatar and the button, which grow no wider than that either.
      .grows(to: .tool)
      .accessibilityIdentifier("profile.followsYou")
  }
}
