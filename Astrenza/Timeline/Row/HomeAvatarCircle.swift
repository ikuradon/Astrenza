import AstrenzaDesign
import HTTPFetch
import HomeTimeline
import NostrKit
import ResolverCore
import Resolvers
import SwiftUI
import TimelineSources

extension Shape where Self == AvatarShape {
  /// The outline chosen for every avatar (docs/spec.md, "Display"). Asked while a view is drawn, another choice draws it
  /// anew.
  @MainActor static var avatar: AvatarShape { avatar(ring: 0) }

  /// Of a ring so wide round one.
  @MainActor static func avatar(ring: CGFloat) -> AvatarShape {
    AvatarShape(AppPreferences.shared.avatars, ring: ring)
  }
}

/// A person's avatar at `size`, in the outline chosen: their loaded picture cropped into it, or while a newer one is on its
/// way the one before it, else their planet (`Stellarid`), else the person's own colour, while their profile or their
/// picture is on its way: a planet never shows just before a picture (`ResolverDisplay.standsIn`).
struct HomeAvatarCircle: View {
  let author: PublicKey
  let profile: HomeProfile?
  /// How many of the row's pictures have loaded (`HomeResolved.picturesReady`). Never drawn: the picture comes from the
  /// image cache, which SwiftUI does not observe, so without a changed value here a picture that loads after the circle
  /// is on screen would not show. Every view that reads a picture without holding the whole post takes it.
  let picturesReady: Int
  let size: CGFloat
  /// A tap loads what waits (mobile data mode): the circle shows a load icon, an overlay, so it keeps its size.
  var waiting = false
  /// Where the picture comes from when no row's resolvers load it.
  var pictures: AccountPictures?
  /// What comes later than the circle fades in (a profile's header).
  var fades = false

  var body: some View {
    let display = ResolverDisplay.shared
    let current = profile?.picture.flatMap { pictures?.loaded[$0] ?? display.image($0, .avatar) }
    let picture = current ?? display.formerImage(profile?.formerPicture, before: profile?.picture, .avatar)
    let hasPlanet = picture == nil && !waiting && display.standsIn(for: author, profile)
    let drawn = picture.map { ObjectIdentifier($0.cgImage) }
    Rectangle()
      .fill(TimelineAuthorIdentity.publicKey(author).placeholderColor.gradient)
      .overlay {
        ZStack {
          if let picture {
            Image(decorative: picture.cgImage, scale: 1).resizable().scaledToFill().id(drawn).transition(.opacity)
          } else if hasPlanet {
            PlanetPicture(person: author, kept: pictures?.planets[author]).transition(.opacity)
          }
          if waiting, current == nil {
            // Over the picture before it, too.
            Image(systemName: "arrow.down.circle").font(.system(size: size * 0.5)).foregroundStyle(.white)
              .shadow(radius: picture == nil ? 0 : 3)
          }
        }
        .animation(fades ? .later : nil, value: drawn)
        .animation(fades ? .later : nil, value: hasPlanet)
      }
      .frame(width: size, height: size)
      .clipShape(.avatar)
      .accessibilityHidden(true)
  }
}

/// Somebody's planet: at once when it is in the picture cache, else as soon as it is drawn, off the main actor.
private struct PlanetPicture: View {
  let person: PublicKey
  /// One drawn ahead.
  let kept: DecodedImage?
  /// The rows of a list are used again for other people.
  @State private var drawn: (person: PublicKey, image: DecodedImage)?

  var body: some View {
    let cached = kept ?? ImageCache.app.planet(of: person)
    ZStack {
      if let image = cached ?? drawn.flatMap({ $0.person == person ? $0.image : nil }) {
        Image(decorative: image.cgImage, scale: 1).resizable().interpolation(.high).scaledToFill()
      } else {
        Color.clear
      }
    }
    .task(id: person) {
      guard cached == nil, let image = await ImageCache.app.drawPlanet(of: person), !Task.isCancelled else { return }
      drawn = (person, image)
    }
  }
}
