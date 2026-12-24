import HTTPFetch
import HomeTimeline
import ResolverCore
import Resolvers
import SwiftUI
import TimelineSources

/// The viewer's page of a picture. It shows the best thumbnail in memory at once (the box's, else the cell's) and asks
/// the app's picture cache for the box's thumbnail directly, through the public loader, outside the list's resolvers, so
/// nothing reaches the timeline. The tap that opened it allows that download in mobile data mode too: the user asked for
/// this picture. Then the picture itself takes the thumbnail's place, decoded larger from the file that is on the disk by
/// now, or downloaded from its own site when a preview server handed over the small copy. It holds that one itself, some
/// 64 MB at most, and each page is a view of its own, so paging lets go of it.
struct ViewerPicture: View {
  let media: HomeMedia
  @State private var loaded: DecodedImage?
  @Environment(\.pictureRoute) private var route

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
  /// account's preview server or the public loader. Then the sharp picture, unless the thumbnail is as sharp.
  private func load(_ url: String) async {
    guard HomeTimelineSource.isLoadable(url), let images = ResolverDisplay.shared.images else { return }
    if images.image(url, .media) == nil {
      switch await images.loadOutcome(url, .media, by: route, tapped: true) {
      case .ready: loaded = images.image(url, .media)
      // The server failed, and its settings keep the lists from asking the site: the full screen always does.
      case .failed where route?.settings.asksSite == false && route?.settings.server != nil: break
      case .failed, .refused, .notCached: return
      }
    }
    guard images.image(url, .media)?.isWhole != true, let image = await images.original(url) else { return }
    loaded = image
  }
}
