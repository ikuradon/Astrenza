import HomeTimeline
import NostrKit
import SwiftUI
import TimelineSources
import TimelineSpikeKit

/// A profile list's header (decision 0002, "Profiles"), every box reserved from its first frame (TL-1 a): the banner at
/// 3:1 of the width, the avatar circle, the name line with the NIP-05 badge slot, the address line, the bio's four
/// lines whatever the bio holds (`lineLimit(_:reservesSpace:)`), the line of "more" and the follow count, the tab bar.
/// The profile, the badge, the follow count and the pictures arriving change what the boxes draw, never their size.
/// Only the user's "more" and "less" change the height, which the list declares (`HomeTimelineSource+Profile`); an
/// open bio keeps the text it opened with (`ProfileHeaderRow.openedBio`).
struct ProfileHeaderRowContent: View {
  let row: ProfileHeaderRow
  @Environment(\.timelineRowActions) private var actions
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @ScaledMetric(relativeTo: .title3) private var nameHeight = TimelineLayoutPolicy.profileNameLineHeight
  @ScaledMetric(relativeTo: .title3) private var badgeWidth = TimelineLayoutPolicy.nip05SlotWidth
  @ScaledMetric(relativeTo: .footnote) private var addressHeight = TimelineLayoutPolicy.profileAddressLineHeight
  @ScaledMetric(relativeTo: .subheadline) private var moreHeight = TimelineLayoutPolicy.profileMoreLineHeight
  @ScaledMetric(relativeTo: .subheadline) private var tabsHeight = TimelineLayoutPolicy.profileTabBarHeight
  /// The whole bio's height and the closed box's, to show "more" only for a bio that needs it (a fixed line either
  /// way).
  @State private var bioHeight: CGFloat = 0
  @State private var boxHeight: CGFloat = 0

  private var header: ProfileHeader { row.header }
  /// Beside the avatar of an accessibility text size the button would leave the name room for a letter.
  private var buttonIsOnBanner: Bool { dynamicTypeSize.isAccessibilitySize }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ProfileBanner(url: header.profile?.banner, picturesReady: header.picturesReady)
        .overlay(alignment: .bottomTrailing) {
          if buttonIsOnBanner {
            ProfileHeaderButton(person: header.author)
              .background(.regularMaterial, in: .capsule)
              .padding(8)
          }
        }
      HStack(alignment: .center, spacing: 12) {
        ProfileHeaderAvatar(header: header)
        VStack(alignment: .leading, spacing: 2) {
          nameLine
          Text(verbatim: address)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .frame(height: addressHeight)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if !buttonIsOnBanner { ProfileHeaderButton(person: header.author) }
      }
      bio
      moreLine
      tabBar
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("profile.header")
  }

  private var nameLine: some View {
    HStack(spacing: 4) {
      name
        .font(.title3.weight(.bold))
        .lineLimit(1)
      ZStack {
        if header.nip05 == .verified {
          Image(systemName: "checkmark.seal.fill").font(.footnote).foregroundStyle(.tint)
            .accessibilityLabel("Verified address")
        }
      }
      .frame(width: badgeWidth)
    }
    .frame(height: nameHeight)
  }

  private var name: Text {
    guard let profile = header.profile, let shown = profile.name else {
      return Text(verbatim: HomeKeyLabel.short(header.author))
    }
    return HomeRichText.text(HomeEmojiText.runs(shown, emoji: profile.emoji), style: .title3, size: dynamicTypeSize) {
      ResolverDisplay.shared.image($0, .emoji)
    }
  }

  /// The NIP-05 address the profile names, else the short key.
  private var address: String {
    header.profile?.nip05.map { "\($0)" } ?? HomeKeyLabel.short(header.author)
  }

  private func bioText(_ bio: ProfileBio) -> Text {
    HomeRichText.text(HomeEmojiText.runs(bio.text, emoji: bio.emoji), style: .subheadline, size: dynamicTypeSize) {
      ResolverDisplay.shared.image($0, .emoji)
    }
  }

  /// Four lines that each hold an emoji glyph, the tallest four lines of the bio can be: the box of a closed bio, and
  /// the least an open one takes. Not the bio itself with `lineLimit(_:reservesSpace:)`: an empty bio reserved no line,
  /// and a line with an emoji is taller than a line of text, so a profile or a newer bio arriving changed the height.
  private var reservedBio: some View {
    let line: [HomeTextRun] = [.text("\u{2007}"), .emoji(shortcode: "", url: "")]
    let lines = Array(
      Array(repeating: line, count: TimelineLayoutPolicy.profileBioLines).joined(separator: [.text("\n")]))
    return HomeRichText.text(lines, style: .subheadline, size: dynamicTypeSize) { _ in nil }
      .fixedSize(horizontal: false, vertical: true)
      .hidden()
  }

  /// Four lines closed, whatever the bio holds (drawn over the reserved box and clipped to it); open, the whole bio it
  /// opened with, at least the reserved box.
  @ViewBuilder private var bio: some View {
    let current = ProfileBio(text: header.about, emoji: header.aboutEmoji)
    Group {
      if let opened = row.openedBio {
        ZStack(alignment: .topLeading) {
          reservedBio
          bioText(opened).fixedSize(horizontal: false, vertical: true)
        }
      } else {
        reservedBio
          .frame(maxWidth: .infinity, alignment: .leading)
          .onGeometryChange(for: CGFloat.self) {
            $0.size.height
          } action: {
            boxHeight = $0
          }
          .overlay(alignment: .topLeading) {
            bioText(current).lineLimit(TimelineLayoutPolicy.profileBioLines)
          }
          .background(alignment: .topLeading) {
            bioText(current)
              .fixedSize(horizontal: false, vertical: true)
              .hidden()
              .onGeometryChange(for: CGFloat.self) {
                $0.size.height
              } action: {
                bioHeight = $0
              }
          }
          .clipped()
      }
    }
    .font(.subheadline)
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityIdentifier("profile.bio")
  }

  private var moreLine: some View {
    HStack(spacing: 8) {
      if row.openedBio != nil {
        Button("less") { actions.perform(.expandBio(false)) }
          .accessibilityIdentifier("profile.less")
      } else if bioHeight > boxHeight + 0.5 {
        Button("more") { actions.perform(.expandBio(true)) }
          .accessibilityIdentifier("profile.more")
      }
      Spacer(minLength: 8)
      Text(header.followCount.map { String(localized: "\($0) following") } ?? String(localized: "Following not known"))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .accessibilityIdentifier("profile.following")
    }
    .font(.subheadline)
    .buttonStyle(.borderless)
    .frame(height: moreHeight)
  }

  private var tabBar: some View {
    HStack(spacing: 0) {
      ForEach(ProfileListTab.allCases, id: \.self) { tab in
        Button {
          actions.perform(.showTab(tab))
        } label: {
          Text(tab.title)
            .font(.subheadline.weight(tab == row.tab ? .semibold : .regular))
            .foregroundStyle(tab == row.tab ? .primary : .secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) {
              Rectangle().fill(tab == row.tab ? Color.accentColor : .clear).frame(height: 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("profile.tab.\(tab.rawValue)")
        .accessibilityAddTraits(tab == row.tab ? .isSelected : [])
      }
    }
    .frame(height: tabsHeight)
  }
}

/// The header's one button: follow on somebody's profile, edit on the account's own. Lower than the avatar beside it in
/// every state and text size, so it never changes the header's height.
private struct ProfileHeaderButton: View {
  let person: PublicKey
  @Environment(\.accountWriter) private var writer

  var body: some View {
    if let writer, writer.account == person {
      Button(
        String(
          localized: "profile.edit", defaultValue: "Edit profile",
          comment: "On the own profile, beside the name, which gets the room this button leaves")
      ) { writer.editProfile() }
      .buttonStyle(ProfileButtonStyle(isProminent: false))
      .accessibilityLabel("Edit profile")
      .accessibilityIdentifier("profile.edit")
    } else {
      ProfileFollowButton(person: person)
    }
  }
}

private struct ProfileButtonStyle: ButtonStyle {
  let isProminent: Bool

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.subheadline.weight(.semibold))
      .padding(.horizontal, 14)
      .frame(height: 34)
      .foregroundStyle(isProminent ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
      .background(isProminent ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.gray.opacity(0.2)), in: .capsule)
      .opacity(configuration.isPressed ? 0.6 : 1)
      .dynamicTypeSize(...DynamicTypeSize.xxLarge)
      .fixedSize()
  }
}

/// Follows the profile's person, or no longer, after a question.
private struct ProfileFollowButton: View {
  let person: PublicKey
  @Environment(\.accountWriter) private var writer
  @State private var asks = false

  var body: some View {
    if let writer, writer.account != person {
      let follows = writer.activity.follows.contains(person)
      Button {
        if follows, writer.canWrite { asks = true } else { change(writer, to: true) }
      } label: {
        // Both words, so that the name beside it keeps its room when the button changes.
        ZStack {
          Text("Following").hidden()
          if writer.changingFollow == person {
            ProgressView().controlSize(.small)
          } else {
            Text(follows ? "Following" : "Follow")
          }
        }
      }
      .buttonStyle(ProfileButtonStyle(isProminent: !follows))
      .disabled(writer.changingFollow != nil)
      .accessibilityLabel(follows ? "Following" : "Follow")
      .accessibilityIdentifier("profile.follow")
      .confirmationDialog("Follow", isPresented: $asks, titleVisibility: .hidden) {
        Button("Unfollow", role: .destructive) { change(writer, to: false) }
      }
    }
  }

  private func change(_ writer: AccountWriter, to follows: Bool) {
    Task { await writer.setFollowing(person, follows) }
  }
}

/// The banner's box: 3:1 of the width, a placeholder fill until its picture loads, then the picture cropped into it.
private struct ProfileBanner: View {
  let url: String?
  /// See `HomeAvatarCircle.picturesReady`.
  let picturesReady: Int

  var body: some View {
    let picture = url.flatMap { ResolverDisplay.shared.image($0, ProfileHeader.bannerUse) }
    Rectangle()
      .fill(Color.gray.opacity(0.2))
      .aspectRatio(TimelineLayoutPolicy.profileBannerAspect, contentMode: .fit)
      .overlay {
        if let picture { Image(decorative: picture.cgImage, scale: 1).resizable().scaledToFill() }
      }
      .clipShape(RoundedRectangle(cornerRadius: 8))
      .accessibilityHidden(true)
  }
}

/// The header's avatar circle. While the header's pictures wait for a tap (`ResolverDisplay.waitsForTap`), one on it
/// loads them (the banner, the avatar and the emoji of the name and the bio, R7); an overlay, so the circle keeps its
/// size.
private struct ProfileHeaderAvatar: View {
  let header: ProfileHeader
  @Environment(\.timelineRowActions) private var actions
  @ScaledMetric(relativeTo: .body) private var size = TimelineLayoutPolicy.profileAvatarSize

  var body: some View {
    let display = ResolverDisplay.shared
    let waiting =
      display.mobileData
      ? header.waitingForTap(ready: { !display.waitsForTap($0, $1) }, loadable: HomeTimelineSource.isLoadable) : []
    HomeAvatarCircle(
      author: header.author, profile: header.profile, picturesReady: header.picturesReady, size: size,
      waiting: !waiting.isEmpty
    )
    .overlay {
      if !waiting.isEmpty {
        Button {
          for job in waiting { actions.perform(.load(job)) }
        } label: {
          Color.clear.contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Load pictures")
      }
    }
  }
}
