import AstrenzaDesign
import HomeTimeline
import NostrKit
import SwiftUI
import TimelineSources
import TimelineSpikeKit

/// A profile list's header (decision 0002, "Profiles"): the room of the banner's lower end and of the avatar
/// (`ProfileTopRoom`), the name line, the line of the address, the bio's first four lines, the line of the website and the
/// lightning address (`ProfileFacts`), the line of "more" and the follow count, the entries of one's own
/// (`CollectedEntries`), the tab bar. What arrives changes what the lines draw, never their size, and what comes later than
/// the header fades in alone (`Later`). A box of which nothing is stored is grey while it may still come.
///
/// The bio and the facts have the room of `ProfileHeaderRow.room`, which the list gives them and declares (TL-1;
/// `HomeTimelineSource+Profile`): what they need, or as much as they can need while nothing of the person is known. The
/// user changes the height too: with "more" and "less", where an open bio keeps the text it opened with
/// (`ProfileHeaderRow.openedBio`), and by giving the person a name or taking it back: the one they chose has a line under
/// it.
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
        ProfileFacts(header: header, room: row.room)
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

  /// Four lines that each hold an emoji glyph, the tallest four lines a bio can be: what is kept for one that may come.
  private var tallestBio: some View {
    let line: [HomeTextRun] = [.text("\u{2007}"), .emoji(shortcode: "", url: "")]
    let lines = Array(
      Array(repeating: line, count: TimelineLayoutPolicy.profileBioLines).joined(separator: [.text("\n")]))
    return HomeRichText.text(lines, style: .subheadline, size: dynamicTypeSize) { _ in nil }
      .fixedSize(horizontal: false, vertical: true)
  }

  /// Nobody wrote one, as far as the height goes: there is no box, and no space round it.
  private var hasBioRoom: Bool {
    if case .fitting(let bio, _) = row.room { return !bio.text.isEmpty }
    return true
  }

  /// The box of a closed bio. What is drawn in it may be newer than what it was made for.
  @ViewBuilder private var bioRoom: some View {
    switch row.room {
    case .kept: tallestBio
    case .fitting(let bio, _):
      bioText(bio).lineLimit(TimelineLayoutPolicy.profileBioLines).fixedSize(horizontal: false, vertical: true)
    }
  }

  /// Closed, as much of the bio as its box holds; open, all of the one it opened with.
  @ViewBuilder private var bio: some View {
    let current = header.bio
    Group {
      if let opened = row.openedBio {
        bioText(opened).fixedSize(horizontal: false, vertical: true)
      } else if hasBioRoom {
        bioRoom
          .hidden()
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

  /// "more" and the follow count beside each other, and below each other where the count would be cut: then the line of
  /// "more" is there with the bio's room, whether there is more or not.
  private var moreLine: some View {
    Group {
      if dynamicTypeSize.isAccessibilitySize {
        VStack(alignment: .leading, spacing: 0) {
          if row.openedBio != nil || hasBioRoom { bioSwitch.frame(height: moreHeight) }
          followCount.frame(height: moreHeight)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
      } else if hasBioRoom, bioHeight > boxHeight + 0.5 {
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
      } else if let count = header.followCount, count > 0 {
        lineButton(Text("\(count) following")) { actions.perform(.showPage(.followed)) }
          .accessibilityIdentifier("profile.following")
      } else {
        // Nobody followed is something to read, and no button that is off.
        (header.followCount == nil ? Text("Following not known") : Text("\(0) following"))
          .foregroundStyle(.textSecondary)
          .lineLimit(1)
          .accessibilityIdentifier("profile.following")
      }
    }
  }
}
