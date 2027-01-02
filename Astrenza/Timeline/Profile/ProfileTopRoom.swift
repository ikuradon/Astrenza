import AstrenzaDesign
import HomeTimeline
import ResolverCore
import SwiftUI
import TimelineSources

/// The first part of a profile's header: the room of the banner's lower end and of the avatar, which `ProfileTop`
/// draws, the button that opens each of them, and `beside` at the right of the avatar. Its height depends on the width
/// and the text size alone.
struct ProfileTopRoom<Beside: View>: View {
  let header: ProfileHeader
  @ViewBuilder let beside: Beside
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    let side = ProfileTopPlaces.side(dynamicTypeSize)
    VStack(spacing: 0) {
      ProfilePictureButton(header: header, picture: .banner)
        .aspectRatio(ProfileTopPlaces.roomAspect, contentMode: .fit)
        .overlay(alignment: .bottomLeading) {
          ProfilePictureButton(header: header, picture: .avatar)
            .frame(width: side, height: side)
            .offset(x: ProfileTopPlaces.margin, y: side / 2)
        }
        .zIndex(1)
      // The button beside is 34 pt high in every text size, and not there for an account that cannot write.
      Color.clear
        .frame(height: max(side / 2 + 4, 46))
        .overlay(alignment: .topTrailing) {
          beside.padding(.top, 12).padding(.trailing, ProfileTopPlaces.margin)
            // Beside the avatar, never under it.
            .padding(.leading, ProfileTopPlaces.margin + side + Space.small)
        }
    }
  }
}

/// Opens the banner or the avatar full screen, when it is there. On mobile data the first tap loads every picture of the
/// header that waits for one. A planet or a plain banner opens nothing, the landscape drawn for a banner does.
private struct ProfilePictureButton: View {
  enum Picture { case banner, avatar }

  let header: ProfileHeader
  let picture: Picture
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    let (waiting, opened) = (header.waitingForTap, opened)
    if waiting.isEmpty, opened == nil {
      Color.clear.accessibilityHidden(true)
    } else {
      Button {
        for job in waiting { actions.perform(.load(job)) }
        if let opened { actions.openMedia(opened) }
      } label: {
        switch picture {
        case .banner: Color.clear.contentShape(Rectangle())
        case .avatar: Color.clear.contentShape(Circle())
        }
      }
      .buttonStyle(.plain)
      .accessibilityLabel(label(opens: opened != nil))
      .accessibilityIdentifier(picture == .banner ? "profile.banner" : "profile.avatar")
    }
  }

  private var opened: MediaViewerItem? {
    let (url, use) =
      switch picture {
      case .banner: (header.profile?.banner, ProfileHeader.bannerUse)
      case .avatar: (header.profile?.picture, ImageUse.avatar)
      }
    let display = ResolverDisplay.shared
    if let url, display.image(url, use) != nil {
      return MediaViewerItem(media: [HomeMedia(url: url, isVideo: false)], tapped: 0)
    }
    guard picture == .banner, display.landscapeStandsIn(for: header.author, header.profile) else { return nil }
    return MediaViewerItem(landscapeOf: header.author)
  }

  private func label(opens: Bool) -> LocalizedStringKey {
    guard opens else { return "Load pictures" }
    return picture == .banner ? "Header image" : "Profile picture"
  }
}
