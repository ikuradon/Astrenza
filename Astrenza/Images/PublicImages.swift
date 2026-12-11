import HTTPFetch
import RelayPool
import SwiftUI

extension PublicImageLoader {
  /// The app's one image loader: one session for every image from a profile or a note (decision 0002, "Loads from
  /// untrusted URLs").
  static let app = PublicImageLoader(loader: PublicHTTPSLoader(userAgent: RelayPoolConfiguration(seed: 0).userAgent))
}

extension EnvironmentValues {
  /// Where views load images from untrusted URLs; tests and previews can put another loader here.
  @Entry var publicImages: PublicImageLoader = .app
}

/// An image from an untrusted URL, decoded to the size it is shown at, inside a frame the caller fixes. The placeholder
/// shows until the image has loaded, and stays when it cannot load.
struct PublicImage<Placeholder: View>: View {
  let url: URL?
  /// The longer side of the box the image fills, in points.
  let side: CGFloat
  @ViewBuilder let placeholder: () -> Placeholder

  @Environment(\.publicImages) private var images
  @Environment(\.displayScale) private var displayScale
  @State private var loaded: (url: URL, image: DecodedImage)?

  var body: some View {
    ZStack {
      if let loaded, loaded.url == url {
        Image(decorative: loaded.image.cgImage, scale: displayScale).resizable().scaledToFill()
      } else {
        placeholder()
      }
    }
    .task(id: url) {
      guard let url else { return }
      let maximumPixelSize = Int((side * displayScale).rounded(.up))
      guard let image = try? await images.image(at: url, maximumPixelSize: maximumPixelSize), !Task.isCancelled
      else { return }
      loaded = (url, image)
    }
  }
}
