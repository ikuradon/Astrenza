import AVFoundation
import HTTPFetch
import HomeTimeline
import NostrKit
import ResolverCore
import Resolvers
import TimelineSources
import UIKit

/// The viewer's page of a picture. It shows the best thumbnail in memory at once (the box's, else the cell's, else the
/// avatar's). Once it
/// is the page on the screen it asks the app's picture cache for the box's thumbnail directly, through the public
/// loader, outside the list's resolvers, so nothing reaches the timeline. The tap that opened it allows that download in
/// mobile data mode too: the user asked for this picture. Then the picture itself takes the thumbnail's place, decoded
/// larger from the file that is on the disk by now, or downloaded from its own site when a preview server handed over
/// the small copy. The page holds that one itself, some 64 MB at most, and lets go of it when it leaves the screen.
/// While there is no picture at all the planet stands for it (docs/spec.md, "While something loads"), over what the list
/// shows of it meanwhile, or a symbol when it could not be loaded; what is there already shows no sign that it gets
/// sharper.
/// Somebody's drawn landscape shows the same way, but is drawn and never loaded. A picture of a post that is being
/// written comes with the viewer's item, and there is nothing more to it.
final class ViewerPicture: UIView {
  let zoom = PictureZoomView()
  private let media: HomeMedia
  private let route: PictureRoute?
  /// The picture blurred, else grey, where it will stand, as on the page of a video (`ViewerVideo.still`). Not where
  /// nobody knows its shape: a picture has no usual one.
  private let still = UIImageView()
  /// Whose drawn landscape it shows, in place of `media`'s picture.
  private let landscape: PublicKey?
  /// The picture itself (`MediaViewerItem.drafted`).
  private let drafted: DecodedImage?
  /// Stands for a picture that is not there: its symbol, or nothing but the planet over it.
  private let empty = UIImageView()
  private let planet = LoadingPlanetView(size: .regular)
  /// How much is there of what this page loads.
  private let arrivals = PictureArrivals()
  /// Nothing brings the picture. Else it is on its way, or will be once the page is on the screen.
  private var isMissing: Bool
  private var loading: Task<Void, Never>?
  /// Hears how the original went, or that there is no picture at all; nil: it is there.
  var told: (OriginalProblem?) -> Void = { _ in }
  /// What the screen has at its edges, where no picture stands.
  var room = UIEdgeInsets.zero {
    didSet {
      guard room != oldValue else { return }
      zoom.keep(room)
      setNeedsLayout()
    }
  }

  init(_ media: HomeMedia, route: PictureRoute?, landscape: PublicKey? = nil, drafted: DecodedImage? = nil) {
    (self.media, self.route, self.landscape, self.drafted) = (media, route, landscape, drafted)
    isMissing = landscape == nil && !Self.mayCome(media.url)
    super.init(frame: .zero)
    still.image = media.blurhash.flatMap(HomeMediaBlur.shared.placeholder).map { UIImage(cgImage: $0) }
    if still.image == nil { still.backgroundColor = .systemGray.withAlphaComponent(0.35) }
    empty.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .largeTitle)
    empty.tintColor = .white.withAlphaComponent(0.5)
    empty.contentMode = .center
    empty.isAccessibilityElement = true
    empty.accessibilityTraits = .image
    empty.accessibilityLabel = media.spokenLabel
    // As over a video.
    planet.tintColor = .white
    if let address = media.pictureAddress {
      zoom.actions = PostMenuItem.spokenActions(PostMenuItem.picture(address))
    }
    for view in [still, empty, planet, zoom] { addSubview(view) }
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
        if zoom.isHidden { stand(isMissing: landscape == nil && !Self.mayCome(media.url)) }
        loading = Task { [weak self, media, route, landscape, arrivals] in
          var problem: OriginalProblem?
          if let landscape {
            if let large = await ImageCache.app.drawLargeLandscape(of: landscape), !Task.isCancelled {
              self?.show(large)
            }
          } else {
            problem = await Self.load(media.url, route, arrivals) { self?.show($0) }
          }
          guard !Task.isCancelled, let self else { return }
          if zoom.isHidden { stand(isMissing: true) }
          told(problem)
        }
      } else {
        zoom.makeWhole()
        showThumbnail()
      }
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    (empty.frame, zoom.frame) = (bounds, bounds)
    still.frame = stillFrame ?? .zero
    let size = planet.frame.size
    planet.frame.origin = CGPoint(
      x: (bounds.midX - size.width / 2).rounded(), y: (bounds.midY - size.height / 2).rounded())
  }

  /// UIKit calls this again whenever what it read has changed.
  override func updateProperties() {
    super.updateProperties()
    let share = arrivals.share(of: media.url, .media)
    planet.part = share?.part
    if !isMissing { empty.accessibilityValue = PictureArrivals.spoken(share) }
  }

  /// Where the picture stands, or what shows of it until it is there. `nil`: nothing does.
  var shown: CGRect? {
    guard zoom.isHidden else { return zoom.pictureFrame }
    return isMissing ? nil : stillFrame
  }

  private var stillFrame: CGRect? {
    media.shape.map { AVMakeRect(aspectRatio: CGSize(width: $0, height: 1), insideRect: bounds.inset(by: room)) }
  }

  private static func mayCome(_ url: String) -> Bool {
    ResolverDisplay.shared.images != nil && HomeTimelineSource.isLoadable(url)
  }

  /// There is no picture.
  private func stand(isMissing: Bool) {
    self.isMissing = isMissing
    (still.isHidden, empty.isHidden, planet.isHidden, zoom.isHidden) = (isMissing, false, isMissing, true)
    empty.image = isMissing ? UIImage(systemName: "photo") : nil
    empty.accessibilityValue = isMissing ? nil : PictureArrivals.spoken(nil)
    setNeedsUpdateProperties()
  }

  private func showThumbnail() {
    if let drafted { return show(drafted) }
    if let landscape, let drawn = ImageCache.app.landscape(of: landscape) { return show(drawn) }
    // Of a person's picture the lists have only the small one.
    let uses = [.media, .mediaCell, .avatar] as [ImageUse]
    let picture = uses.lazy.compactMap { ResolverDisplay.shared.image(self.media.url, $0) }.first
    if let picture { return show(picture) }
    zoom.letGo()
    stand(isMissing: isMissing)
  }

  private func show(_ picture: DecodedImage) {
    (still.isHidden, empty.isHidden, planet.isHidden, zoom.isHidden) = (true, true, true, false)
    zoom.show(picture, label: media.spokenLabel)
  }

  /// The box's thumbnail of `url`, when memory does not hold it: through the app's picture cache, so through the
  /// account's preview server or the public loader. Then the sharp picture, unless the thumbnail is as sharp; why there is
  /// none, if so.
  private static func load(
    _ url: String, _ route: PictureRoute?, _ arrivals: PictureArrivals, _ show: (DecodedImage) -> Void
  ) async -> OriginalProblem? {
    guard HomeTimelineSource.isLoadable(url), let images = ResolverDisplay.shared.images else { return nil }
    // Over both loads: the planet stands there until a picture does.
    let hears = arrivals.hears(of: url, .media)
    defer { hears(nil) }
    if images.image(url, .media) == nil {
      let arriving: ImageCache.Arriving = { if let part = $0 { hears(part) } }
      let outcome = await images.loadOutcome(url, .media, by: route, tapped: true, arriving: arriving)
      if let thumbnail = images.image(url, .media), !Task.isCancelled { show(thumbnail) }
      if leavesNoOriginal(outcome, route) { return .notLoaded }
    }
    guard !Task.isCancelled, images.image(url, .media)?.isWhole != true else { return nil }
    switch await LoadProgress.tell({ hears($0) }, of: { await images.original(url) }) {
    case .ready(let image):
      if !Task.isCancelled { show(image) }
      return nil
    case .failed: return .notLoaded
    case .tooLarge: return .tooLarge
    }
  }

  /// Whether asking the site for the original would be in vain after a thumbnail that ended so.
  private static func leavesNoOriginal(_ outcome: ImageCache.Outcome, _ route: PictureRoute?) -> Bool {
    switch outcome {
    // What is refused may be too large for a list only.
    case .ready, .refused: false
    // The server failed, and its settings keep the lists from asking the site: the full screen always does.
    case .failed: route?.settings.asksSite != false || route?.settings.server == nil
    case .notCached: true
    }
  }
}
