import HTTPFetch
import HomeTimeline
import ResolverCore
import Resolvers
import SwiftUI
import TimelineSources

/// The viewer's page of a picture. It shows the best thumbnail in memory at once (the box's, else the cell's) and asks
/// the app's picture cache for the box's thumbnail directly, through the public loader, outside the list's resolvers, so
/// nothing reaches the timeline. The tap that opened it allows that download in mobile data mode too: the user asked for
/// this picture. Then the picture itself, decoded larger from the file that is on the disk by now, takes the thumbnail's
/// place. It holds that one itself, some 64 MB at most, and each page is a view of its own, so paging lets go of it.
struct ViewerPicture: View {
  let media: HomeMedia
  @State private var loaded: DecodedImage?

  var body: some View {
    let display = ResolverDisplay.shared
    let url = media.url
    Group {
      if let picture = loaded ?? display.image(url, .media) ?? display.image(url, .mediaCell) {
        GeometryReader { area in
          ZoomedPicture(picture: picture, label: media.spokenLabel, room: area.safeAreaInsets)
            .ignoresSafeArea()
        }
      } else {
        Image(systemName: "photo").font(.largeTitle).foregroundStyle(.white.opacity(0.5))
          .accessibilityLabel(media.spokenLabel)
      }
    }
    .task { await load(url) }
  }

  /// The box's thumbnail of `url`, when memory does not hold it: through the app's picture cache, so through the
  /// public loader. Then the sharp picture, unless the thumbnail is as sharp.
  private func load(_ url: String) async {
    guard HomeTimelineSource.isLoadable(url), let images = ResolverDisplay.shared.images else { return }
    if images.image(url, .media) == nil {
      guard await images.load(url, .media), let image = images.image(url, .media) else { return }
      loaded = image
    }
    guard images.image(url, .media)?.isWhole != true, let image = await images.full(url) else { return }
    loaded = image
  }
}
