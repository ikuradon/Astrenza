import QuartzCore
import ResolverCore
import SwiftUI

/// What the box of a picture draws (docs/spec.md, "While something loads"): the picture, and until it is there whatever
/// stands in for it, with the planet over that once it takes a moment. The picture fades in only where the planet was
/// seen, so one that is on the device just stands there. The box gives it its size.
struct ComingPicture<Picture: View, StandIn: View>: View {
  let url: String
  let use: ImageUse
  let isThere: Bool
  let isComing: Bool
  /// The stand-in has colours.
  let isOnPicture: Bool
  @ViewBuilder let picture: () -> Picture
  @ViewBuilder let standIn: () -> StandIn
  @State private var wait = PictureWait()

  var body: some View {
    ZStack {
      if isThere { picture() } else { standIn() }
      if isComing {
        PicturePlanet(url: url, use: use, isOnPicture: isOnPicture, wait: wait)
          .allowsHitTesting(false)
          // The box says that a picture is here, and that it is loading.
          .accessibilityHidden(true)
      }
    }
    .animation(wait.wasSeen ? .easeOut(duration: 0.25) : nil, value: isThere)
    .onAppear { wait.isOnScreen = true }
    .onDisappear { wait.isOnScreen = false }
  }
}

/// How long the planet of a picture's box has been there.
@MainActor
final class PictureWait {
  /// In seconds: what comes sooner shows no planet.
  static let patience = 0.2
  /// A list measures rows it does not show, and keeps the cell of one that scrolled away, hidden, for the next: no
  /// planet turns in them.
  var isOnScreen = false { didSet { planet?.isHidden = !isOnScreen } }
  weak var planet: LoadingPlanetView? { didSet { planet?.isHidden = !isOnScreen } }
  private var began: Double?

  func begin() { began = CACurrentMediaTime() }

  func end() { began = nil }

  var wasSeen: Bool { began.map { CACurrentMediaTime() - $0 > Self.patience } ?? false }
}
