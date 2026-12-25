import HTTPFetch
import HomeTimeline
import NostrKit
import Resolvers
import TimelineSources
import UIKit

/// A person's banner, cropped into whatever room it has: their picture, or the landscape drawn for somebody without one
/// (`StellaridBanner`), or a plain colour while it is not known yet which of them it is (`landscapeStandsIn`), so that
/// a landscape never shows just before a picture. While a newer picture is on its way the one before it stands. What
/// comes later than the rest of the profile fades in.
final class ProfileBannerView: UIView {
  var row: TimelineRowModel? {
    didSet {
      guard row !== oldValue else { return }
      setNeedsUpdateProperties()
      // It may be set in a layout pass, and shows in the frame that ends with it.
      updatePropertiesIfNeeded()
    }
  }
  var hasPicture: Bool { picture.image != nil }
  private let picture = UIImageView()
  /// Held: the picture cache may let go of it.
  private var landscape: (person: PublicKey, image: DecodedImage)?
  private var isLandscape = false
  /// What it drew before it was on the screen shows at once.
  private var wasDrawn = false

  init() {
    super.init(frame: .zero)
    backgroundColor = .systemGray5
    clipsToBounds = true
    isUserInteractionEnabled = false
    accessibilityElementsHidden = true
    picture.contentMode = .scaleAspectFill
    addSubview(picture)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  /// UIKit runs it again when the row's content, which it reads, changes.
  override func updateProperties() {
    super.updateProperties()
    guard case .profileHeader(let shown) = row?.content else { return }
    let header = shown.header
    let display = ResolverDisplay.shared
    let (banner, former, use) = (header.profile?.banner, header.profile?.formerBanner, ProfileHeader.bannerUse)
    let loaded = banner.flatMap { display.image($0, use) } ?? display.formerImage(former, before: banner, use)
    isLandscape = loaded == nil && display.landscapeStandsIn(for: header.author, header.profile)
    let image = isLandscape ? drawnLandscape(of: header.author) : loaded
    defer { wasDrawn = window != nil }
    guard image?.cgImage !== picture.image?.cgImage else { return }
    if wasDrawn {
      let fade = CATransition()
      fade.type = .fade
      fade.duration = ProfileTimelineModel.Times.fade
      layer.add(fade, forKey: "fade")
    }
    picture.image = image.map { UIImage(cgImage: $0.cgImage) }
    setNeedsLayout()
  }

  /// The middle of a picture, and the lower end of a landscape: it stands on it, and has sky to spare.
  override func layoutSubviews() {
    super.layoutSubviews()
    picture.frame = bounds
    guard isLandscape, let size = picture.image?.size, size.width > 0 else { return }
    let height = max(bounds.height, bounds.width * size.height / size.width)
    picture.frame = CGRect(x: 0, y: bounds.maxY - height, width: bounds.width, height: height)
  }

  /// At once when it was drawn before, else as soon as it is, off the main actor.
  private func drawnLandscape(of person: PublicKey) -> DecodedImage? {
    if landscape?.person != person { landscape = ImageCache.app.landscape(of: person).map { (person, $0) } }
    if let landscape { return landscape.image }
    Task { [weak self] in
      guard let image = await ImageCache.app.drawLandscape(of: person), let self else { return }
      landscape = (person, image)
      setNeedsUpdateProperties()
    }
    return nil
  }
}
