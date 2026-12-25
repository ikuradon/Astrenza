import HomeTimeline
import ResolverCore
import SwiftUI
import TimelineSources
import UIKit

/// Where a profile's banner and avatar stand (decision 0002, "Profiles"), from the top of the screen: functions of
/// where the header's row is and of nothing else, so they are right in every frame, whatever moved the list: a finger,
/// a fling, the list's own compensation, a turn of the phone, or the other tab's list in this one's place.
struct ProfileTopPlaces: Equatable {
  /// The top of the header's row.
  let header: CGFloat
  let width: CGFloat
  /// The bottom of the bar, where the row rests, and the middle of the bar's buttons.
  let bar: CGFloat
  let barMiddle: CGFloat
  /// The avatar's side in the header.
  let side: CGFloat
  let reducesMotion: Bool

  static let margin: CGFloat = 16
  /// The width by the height of the room the row keeps for the banner's lower end. The rest of it lies above the row.
  static let roomAspect: CGFloat = 5
  static let sideInBar: CGFloat = 32
  /// Larger, it would reach into the bar.
  private static let largestSide: CGFloat = 104

  static func side(_ size: DynamicTypeSize) -> CGFloat {
    let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
    let scaled = UIFontMetrics(forTextStyle: .body)
      .scaledValue(for: TimelineLayoutPolicy.profileAvatarSize, compatibleWith: traits)
    return min(scaled, largestSide)
  }

  private var room: CGFloat { width / Self.roomAspect }

  /// From the top of the screen to the end of its room in the row. It goes up with the row, and a pull stretches it.
  var banner: CGRect {
    let top = min(0, header - bar)
    return CGRect(x: 0, y: top, width: width, height: max(header + room - top, 0))
  }

  /// It fades into the list's colour on its way up, and is nearly gone when the rows begin to go under the bar: what
  /// covers them there comes in one frame.
  var bannerOpacity: CGFloat {
    let done = min(max((bar - header) / room, 0), 1)
    return 1 - 0.85 * done * done
  }

  /// The banner's lower end is under the bar, and what stands below it follows.
  var rowsAreUnderBar: Bool { header + room <= bar }

  struct Avatar: Equatable {
    var centre: CGPoint
    var side: CGFloat
    var opacity: CGFloat = 1
  }

  /// At rest it lies over the banner's lower edge. It goes up with the row until it is in the middle of the bar, gets
  /// smaller and leaves the left edge on the way, slowly at first, and stays there. With Reduce Motion it goes under the
  /// bar with the row, and a small one fades in in the bar after it.
  var avatar: Avatar {
    let resting = Avatar(centre: CGPoint(x: Self.margin + side / 2, y: header + room), side: side)
    let docked = Avatar(centre: CGPoint(x: width / 2, y: barMiddle), side: Self.sideInBar)
    if reducesMotion {
      let below = resting.centre.y + side / 2 - bar
      if below > 0 { return Avatar(centre: resting.centre, side: side, opacity: min(below / side, 1)) }
      return Avatar(centre: docked.centre, side: docked.side, opacity: min(-below / docked.side, 1))
    }
    let way = bar + room - barMiddle
    let done = way > 0 ? min(max((bar - header) / way, 0), 1) : 1
    return Avatar(
      centre: CGPoint(
        x: resting.centre.x + (docked.centre.x - resting.centre.x) * done * done,
        y: max(resting.centre.y, docked.centre.y)),
      side: side + (docked.side - side) * done)
  }
}

/// The banner behind a profile's list and the avatar over it. The header's row keeps their room and their buttons
/// (`ProfileTopRoom`) and draws neither, so they can leave it: the banner reaches under the bar, the avatar into it.
@MainActor
final class ProfileTop {
  private let banner = ProfileBannerView()
  /// Stays at the top of the screen while the banner goes up under it.
  private let shade = ProfileShadeView()
  private let avatar = ProfileAvatarView()

  /// The avatar goes over the list's whole screen, `screen`, whose place the list has too.
  init(list: UICollectionView, screen: UIView) {
    // Behind the rows, and behind the refresh control.
    banner.layer.zPosition = -2
    shade.layer.zPosition = -1
    list.addSubview(banner)
    list.addSubview(shade)
    screen.addSubview(avatar)
  }

  var hasBannerPicture: Bool { banner.hasPicture }
  private(set) var places: ProfileTopPlaces?

  /// `beside`: what the list leaves free on both sides, on a phone that lies on its side.
  func place(_ places: ProfileTopPlaces, row: TimelineRowModel, in list: UICollectionView, beside: UIEdgeInsets) {
    (banner.row, avatar.row) = (row, row)
    self.places = places
    let screen = list.contentOffset.y
    let sides = UIEdgeInsets(top: 0, left: -beside.left, bottom: 0, right: -beside.right)
    banner.frame = places.banner.offsetBy(dx: 0, dy: screen).inset(by: sides)
    banner.alpha = places.bannerOpacity
    shade.frame = CGRect(x: 0, y: screen, width: places.width, height: places.bar).inset(by: sides)
    // Under a bar without a title UIKit leaves the rows as they are. It covers them in every list with one, but there
    // from the first point of the way: it would cover the banner.
    let effect: UIScrollEdgeEffect.Style = places.rowsAreUnderBar ? .hard : .automatic
    if list.topEdgeEffect.style != effect { list.topEdgeEffect.style = effect }
    let place = places.avatar
    avatar.show(side: places.side)
    avatar.transform = CGAffineTransform(scaleX: place.side / places.side, y: place.side / places.side)
    avatar.center = CGPoint(x: list.frame.minX + place.centre.x, y: list.frame.minY + place.centre.y)
    avatar.alpha = place.opacity
  }
}

/// A person's banner, cropped into whatever room it has.
private final class ProfileBannerView: UIView {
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

  init() {
    super.init(frame: .zero)
    backgroundColor = .systemGray5
    clipsToBounds = true
    isUserInteractionEnabled = false
    accessibilityElementsHidden = true
    picture.contentMode = .scaleAspectFill
    picture.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    addSubview(picture)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  /// UIKit runs it again when the row's content, which it reads, changes.
  override func updateProperties() {
    super.updateProperties()
    guard case .profileHeader(let shown) = row?.content else { return }
    picture.image = Self.picture(of: shown.header)
  }

  /// The one place that says what the banner shows; `nil`: its plain colour.
  private static func picture(of header: ProfileHeader) -> UIImage? {
    let loaded = header.profile?.banner.flatMap { ResolverDisplay.shared.image($0, ProfileHeader.bannerUse) }
    return loaded.map { UIImage(cgImage: $0.cgImage) }
  }
}

/// The list's own colour, fading out under the bar: a banner of any colours can lie there, and the time and the battery
/// above it are black in the light and white in the dark whatever is behind them.
private final class ProfileShadeView: UIView {
  override static var layerClass: AnyClass { CAGradientLayer.self }

  init() {
    super.init(frame: .zero)
    isUserInteractionEnabled = false
    accessibilityElementsHidden = true
    draw()
    registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: ProfileShadeView, _) in view.draw() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func draw() {
    guard let gradient = layer as? CAGradientLayer else { return }
    let colour = UIColor.systemBackground.resolvedColor(with: traitCollection)
    gradient.colors = [0.65, 0.55, 0].map { colour.withAlphaComponent($0).cgColor }
    gradient.locations = [0, 0.4, 1]
  }
}

/// A person's avatar in a ring of the list's own colour. It takes no touch: one on it would not scroll the list.
private final class ProfileAvatarView: UIView {
  private static let ring: CGFloat = 4
  var row: TimelineRowModel? {
    didSet { if row !== oldValue { side = 0 } }
  }
  private var side: CGFloat = 0
  private var content: (UIView & UIContentView)?

  init() {
    super.init(frame: .zero)
    isUserInteractionEnabled = false
    accessibilityElementsHidden = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(side: CGFloat) {
    guard side != self.side, let row else { return }
    self.side = side
    let configuration = UIHostingConfiguration {
      ProfileAvatarCircle(row: row, side: side).padding(Self.ring).background(Color(.systemBackground), in: .circle)
    }
    .margins(.all, 0)
    bounds.size = CGSize(width: side + 2 * Self.ring, height: side + 2 * Self.ring)
    if let content {
      content.configuration = configuration
    } else {
      let view = configuration.makeContentView()
      view.backgroundColor = .clear
      view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      addSubview(view)
      content = view
    }
    content?.frame = bounds
  }
}

private struct ProfileAvatarCircle: View {
  let row: TimelineRowModel
  let side: CGFloat

  var body: some View {
    if case .profileHeader(let shown) = row.content {
      let header = shown.header
      HomeAvatarCircle(
        author: header.author, profile: header.profile, picturesReady: header.picturesReady, size: side,
        waiting: !header.waitingForTap.isEmpty)
    }
  }
}

extension ProfileHeader {
  /// The pictures that a tap on the banner or the avatar loads, on mobile data (R7).
  @MainActor var waitingForTap: [ResolveJob] {
    let display = ResolverDisplay.shared
    guard display.mobileData else { return [] }
    return waitingForTap(ready: { !display.waitsForTap($0, $1) }, loadable: HomeTimelineSource.isLoadable)
  }
}
