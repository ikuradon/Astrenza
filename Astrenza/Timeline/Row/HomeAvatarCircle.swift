import HomeTimeline
import NostrKit
import ResolverCore
import SwiftUI
import TimelineSources

/// A person's avatar at `size`: their loaded picture cropped into a circle, else a circle of the person's own colour
/// with the first letter of their name. The colour is there before the profile is, so a circle never changes from grey
/// to a colour, only from the colour to the picture.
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

  var body: some View {
    let picture = profile?.picture.flatMap { ResolverDisplay.shared.image($0, .avatar) }
    Circle()
      .fill(TimelineAuthorIdentity.publicKey(author).placeholderColor.gradient)
      .overlay {
        if let picture {
          Image(decorative: picture.cgImage, scale: 1).resizable().scaledToFill()
        } else if waiting {
          Image(systemName: "arrow.down.circle").font(.system(size: size * 0.5)).foregroundStyle(.white)
        } else if let initial = Self.initial(profile?.name) {
          Text(verbatim: initial).font(.system(size: size * 0.45, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
        } else {
          Image(systemName: "person.fill").font(.system(size: size * 0.45)).foregroundStyle(.white.opacity(0.8))
        }
      }
      .frame(width: size, height: size)
      .clipShape(Circle())
      .accessibilityHidden(true)
  }

  /// The first letter or digit of a name, in capitals.
  static func initial(_ name: String?) -> String? {
    name?.first { $0.isLetter || $0.isNumber }.map { $0.uppercased() }
  }
}
