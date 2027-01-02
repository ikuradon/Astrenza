import AstrenzaDesign
import HomeTimeline
import NostrKit
import SwiftUI
import TimelineSources
import TimelineSpikeKit

/// A profile list's header (decision 0002, "Profiles"), every box reserved from its first frame (TL-1 a): the room of the
/// banner's lower end and of the avatar (`ProfileTopRoom`), the name line, the line of the address, the bio's four
/// lines whatever the bio holds (`lineLimit(_:reservesSpace:)`), the line of the website and the lightning address
/// (`ProfileFacts`), the line of "more" and the follow count, the entries of one's own (`CollectedEntries`), the tab bar.
/// The profile, the address's check, the follow count and the pictures arriving change what the boxes draw, never their
/// size, and what comes later than the header fades in alone (`Later`). A box of which nothing is stored is grey while it
/// may still come. Only the user changes the height, which the list declares (`HomeTimelineSource+Profile`): with "more"
/// and "less", where an open bio keeps the text it opened with (`ProfileHeaderRow.openedBio`), and by giving the person a
/// name or taking it back: the one they chose has a line under it.
struct ProfileHeaderRowContent: View {
  let row: ProfileHeaderRow
  @Environment(\.timelineRowActions) private var actions
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @ScaledMetric(relativeTo: .title3) private var nameHeight = TimelineLayoutPolicy.profileNameLineHeight
  @ScaledMetric(relativeTo: .subheadline) private var publicNameHeight = TimelineLayoutPolicy.nameLineHeight
  @ScaledMetric(relativeTo: .subheadline) private var moreHeight = TimelineLayoutPolicy.profileMoreLineHeight
  @ScaledMetric(relativeTo: .subheadline) private var tabsHeight = TimelineLayoutPolicy.profileTabBarHeight
  /// The whole bio's height and the closed box's, to show "more" only for a bio that needs it (a fixed line either
  /// way).
  @State private var bioHeight: CGFloat = 0
  @State private var boxHeight: CGFloat = 0

  private var header: ProfileHeader { row.header }
  /// Nothing is stored of the person, and it may still come.
  private var awaitsProfile: Bool {
    header.isAwaited && header.profile?.isStored != true && !ResolverDisplay.shared.hasNoProfile(header.author)
  }

  /// The top goes from edge to edge, so the row leaves the margins to the header.
  var body: some View {
    VStack(spacing: 8) {
      ProfileTopRoom(header: header) {
        HStack(spacing: 8) {
          Later([header.followsReader], alignment: .trailing) { if header.followsReader { FollowsYouMark() } }
          ProfileHeaderButton(person: header.author).layoutPriority(1)
        }
      }
      VStack(alignment: .leading, spacing: 8) {
        VStack(alignment: .leading, spacing: 2) {
          nameLine
          if header.hasPetname { publicNameLine }
          addressLine
        }
        bio
        ProfileFacts(header: header)
        moreLine
        if header.isOwn { CollectedEntries() }
        ProfileTabBar(shown: row.tab, height: tabsHeight)
      }
      .padding(.horizontal, ProfileTopPlaces.margin)
    }
    .padding(.bottom, 12)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("profile.header")
  }

  private var nameLine: some View {
    let profile = header.profile
    return Later([profile?.name, profile?.handle, profile?.emoji, awaitsProfile]) {
      if awaitsProfile, !header.hasPetname {
        GreyBox(width: 160).accessibilityElement().accessibilityLabel("Loading")
      } else {
        NameAndHandle(
          name: name.font(.role(.profileName)), handle: header.hasPetname ? nil : profile?.handle,
          handleFont: .role(.rowText))
      }
    }
    .frame(height: nameHeight)
  }

  /// Under the name the user gave them, so that nobody passes for somebody else.
  private var publicNameLine: some View {
    let profile = header.profile
    return Later([profile?.publicName, profile?.publicHandle, profile?.publicEmoji, awaitsProfile]) {
      if awaitsProfile {
        GreyBox(width: 130).accessibilityElement().accessibilityLabel("Loading")
      } else {
        PublicNameLine(person: header.author, profile: profile)
          .foregroundStyle(.textSecondary)
          .accessibilityElement(children: .combine)
          .accessibilityIdentifier("profile.publicName")
      }
    }
    .frame(height: publicNameHeight)
  }

  /// The mark beside the address comes from its server, after the address itself.
  private var addressLine: some View {
    Later([header.profile?.nip05, header.profile?.name, awaitsProfile]) {
      HomeAddressLine(author: header.author, profile: header.profile, verdict: header.nip05)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .leading) { if awaitsProfile { GreyBox(width: 110) } }
    }
    .animation(.later, value: header.nip05)
  }

  private var name: Text {
    guard let profile = header.profile, let shown = profile.name else {
      return Text(verbatim: HomeKeyLabel.fitting(header.author, dynamicTypeSize))
    }
    return HomeRichText.text(HomeEmojiText.runs(shown, emoji: profile.emoji), style: .title3, size: dynamicTypeSize) {
      ResolverDisplay.shared.image($0, .emoji)
    }
  }

  private func bioText(_ bio: ProfileBio) -> Text {
    HomeRichText.text(bio.runs, names: bio.names, style: .subheadline, size: dynamicTypeSize) {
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
    let current = header.bio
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
            Later([current, awaitsProfile]) {
              if awaitsProfile {
                GreyLines(count: TimelineLayoutPolicy.profileBioLines)
              } else {
                bioText(current).lineLimit(TimelineLayoutPolicy.profileBioLines)
              }
            }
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
    .font(.role(.rowText))
    .frame(maxWidth: .infinity, alignment: .leading)
    .environment(\.openURL, actions.opensLinks)
    .accessibilityIdentifier("profile.bio")
  }

  /// "more" and the follow count beside each other, and below each other where the count would be cut: then both lines are
  /// there from the first frame, as everything here.
  private var moreLine: some View {
    Group {
      if dynamicTypeSize.isAccessibilitySize {
        VStack(alignment: .leading, spacing: 0) {
          bioSwitch.frame(height: moreHeight)
          followCount.frame(height: moreHeight)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: TimelineLayoutPolicy.profileLinesOfLargeText * moreHeight)
      } else {
        HStack(spacing: 8) {
          bioSwitch
          Spacer(minLength: 8)
          followCount
        }
        .frame(height: moreHeight)
      }
    }
    .font(.role(.rowText))
    .buttonStyle(.quiet(.inLine))
  }

  private var bioSwitch: some View {
    ZStack {
      // Its line stays when there is nothing to open.
      Color.clear.frame(width: 0)
      if row.openedBio != nil {
        lineButton(Text("less")) { actions.perform(.expandBio(false)) }.accessibilityIdentifier("profile.less")
      } else if bioHeight > boxHeight + 0.5 {
        lineButton(Text("more")) { actions.perform(.expandBio(true)) }.accessibilityIdentifier("profile.more")
      }
    }
  }

  private func lineButton(_ title: Text, _ action: @escaping () -> Void) -> some View {
    Button(action: action) { title.lineLimit(1).frame(maxHeight: .infinity).contentShape(.rect) }
  }

  private var followCount: some View {
    let awaitsCount = header.isAwaited && header.followCount == nil
    return Later([header.followCount, awaitsCount], alignment: .trailing) {
      if awaitsCount {
        GreyBox(width: 90)
      } else if let count = header.followCount {
        lineButton(Text("\(count) following")) { actions.perform(.showPage(.followed)) }
          .disabled(count == 0)
          .accessibilityIdentifier("profile.following")
      } else {
        Text("Following not known")
          .foregroundStyle(.textSecondary)
          .lineLimit(1)
          .accessibilityIdentifier("profile.following")
      }
    }
  }
}
