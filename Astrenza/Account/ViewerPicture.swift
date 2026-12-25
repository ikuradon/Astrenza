import HTTPFetch
import HomeTimeline
import ResolverCore
import Resolvers
import TimelineSources
import UIKit

/// The viewer's page of a picture. It shows the best thumbnail in memory at once (the box's, else the cell's). Once it
/// is the page on the screen it asks the app's picture cache for the box's thumbnail directly, through the public
/// loader, outside the list's resolvers, so nothing reaches the timeline. The tap that opened it allows that download in
/// mobile data mode too: the user asked for this picture. Then the picture itself takes the thumbnail's place, decoded
/// larger from the file that is on the disk by now, or downloaded from its own site when a preview server handed over
/// the small copy. The page holds that one itself, some 64 MB at most, and lets go of it when it leaves the screen.
final class ViewerPicture: UIView {
  let zoom = PictureZoomView()
  private let media: HomeMedia
  private let route: PictureRoute?
  private let symbol = UIImageView(image: UIImage(systemName: "photo"))
  private var loading: Task<Void, Never>?

  init(_ media: HomeMedia, route: PictureRoute?) {
    (self.media, self.route) = (media, route)
    super.init(frame: .zero)
    symbol.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .largeTitle)
    symbol.tintColor = .white.withAlphaComponent(0.5)
    symbol.contentMode = .center
    symbol.isAccessibilityElement = true
    symbol.accessibilityLabel = media.spokenLabel
    for view in [symbol, zoom] { addSubview(view) }
    showThumbnail()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  deinit { loading?.cancel() }

  /// It came onto the screen, or left it: only there it holds more than the thumbnail.
  var isOnScreen = false {
    didSet {
      guard isOnScreen != oldValue else { return }
      loading?.cancel()
      if isOnScreen {
        loading = Task { [weak self, media, route] in await Self.load(media.url, route) { self?.show($0) } }
      } else {
        zoom.makeWhole()
        showThumbnail()
      }
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    (symbol.frame, zoom.frame) = (bounds, bounds)
  }

  private func showThumbnail() {
    let display = ResolverDisplay.shared
    let picture = display.image(media.url, .media) ?? display.image(media.url, .mediaCell)
    symbol.isHidden = picture != nil
    zoom.isHidden = picture == nil
    if let picture { zoom.show(picture, label: media.spokenLabel) } else { zoom.letGo() }
  }

  private func show(_ picture: DecodedImage) {
    (symbol.isHidden, zoom.isHidden) = (true, false)
    zoom.show(picture, label: media.spokenLabel)
  }

  /// The box's thumbnail of `url`, when memory does not hold it: through the app's picture cache, so through the
  /// account's preview server or the public loader. Then the sharp picture, unless the thumbnail is as sharp.
  private static func load(_ url: String, _ route: PictureRoute?, _ show: (DecodedImage) -> Void) async {
    guard HomeTimelineSource.isLoadable(url), let images = ResolverDisplay.shared.images else { return }
    if images.image(url, .media) == nil {
      switch await images.loadOutcome(url, .media, by: route, tapped: true) {
      case .ready:
        guard !Task.isCancelled, let thumbnail = images.image(url, .media) else { return }
        show(thumbnail)
      // The server failed, and its settings keep the lists from asking the site: the full screen always does.
      case .failed where route?.settings.asksSite == false && route?.settings.server != nil: break
      case .failed, .refused, .notCached: return
      }
    }
    guard images.image(url, .media)?.isWhole != true, let image = await images.original(url), !Task.isCancelled
    else { return }
    show(image)
  }
}
