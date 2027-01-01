import HTTPFetch
import UIKit

/// A picture that a pinch or a double tap enlarges and a finger moves (decision 0009): `UIScrollView`'s zoom, over the
/// whole screen. At rest it stands whole between the screen's edges (`room`), and there it has nothing to scroll, so a
/// drag is the viewer's. A picture that comes later with more detail takes this one's place as it stands.
final class PictureZoomView: UIScrollView, UIScrollViewDelegate {
  /// What the picture's place comes from: only another one makes it whole again.
  private struct Place: Equatable {
    var screen = CGSize.zero
    var room = UIEdgeInsets.zero
    /// The source's shape, not the decode's, whose sides are rounded: a sharper one does not move it.
    var shape = CGSize.zero
  }

  /// A tap waits until it is no double tap.
  let doubleTap = UITapGestureRecognizer()
  /// What a tap does for those who cannot touch the picture where nothing of the app is (Full Keyboard Access, Voice
  /// Control).
  var activated: () -> Void = {}
  private let pictureView = ActivatedImageView()
  private var place = Place()
  private var pixelWidth: CGFloat = 0

  init() {
    super.init(frame: .zero)
    delegate = self
    showsVerticalScrollIndicator = false
    showsHorizontalScrollIndicator = false
    contentInsetAdjustmentBehavior = .never
    // A tap on the status bar is for no one while the viewer is open (`CoveredLists`).
    scrollsToTop = false
    decelerationRate = .fast
    pictureView.isAccessibilityElement = true
    pictureView.accessibilityTraits = .image
    pictureView.accessibilityRespondsToUserInteraction = true
    pictureView.accessibilityIdentifier = "media.viewer.picture"
    pictureView.activated = { [weak self] in self?.activated() }
    addSubview(pictureView)
    doubleTap.addTarget(self, action: #selector(doubleTapped))
    doubleTap.numberOfTapsRequired = 2
    addGestureRecognizer(doubleTap)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  var isEnlarged: Bool { zoomScale > 1.01 }

  /// Where the picture is, as the view beside this one sees it. `nil`: there is none.
  var pictureFrame: CGRect? {
    layoutIfNeeded()
    return pictureView.frame.isEmpty ? nil : convert(pictureView.frame, to: superview)
  }

  /// What the picture's menu has, for VoiceOver.
  var actions: [UIAccessibilityCustomAction] = [] { didSet { pictureView.accessibilityCustomActions = actions } }

  func show(_ picture: DecodedImage, label: String) {
    pictureView.image = UIImage(cgImage: picture.cgImage)
    pictureView.accessibilityLabel = label
    pixelWidth = CGFloat(picture.pixelWidth)
    place.shape = CGSize(width: picture.sourceWidth, height: picture.sourceHeight)
    setNeedsLayout()
  }

  /// Nothing took the picture's place, and it can take 64 MB.
  func letGo() { pictureView.image = nil }

  func keep(_ room: UIEdgeInsets) {
    guard place.room != room else { return }
    place.room = room
    setNeedsLayout()
  }

  /// The next layout places it as if it were new.
  func makeWhole() {
    guard isEnlarged else { return }
    laidOut = Place()
    setNeedsLayout()
  }

  private var laidOut = Place()

  override func layoutSubviews() {
    super.layoutSubviews()
    place.screen = bounds.size
    let size = wholeSize
    guard size.width > 0, size.height > 0 else { return }
    if place != laidOut {
      laidOut = place
      zoomScale = 1
      pictureView.frame = CGRect(origin: .zero, size: size)
      contentSize = size
      centre()
      contentOffset = CGPoint(x: -contentInset.left, y: -contentInset.top)
    }
    // Far enough to tell the picture's pixels apart, and for a long strip to fill the screen's width.
    maximumZoomScale = max(3, pixelWidth / size.width, fillingScale)
  }

  /// The picture as large as it fits.
  private var wholeSize: CGSize {
    let area = CGSize(
      width: place.screen.width - place.room.left - place.room.right,
      height: place.screen.height - place.room.top - place.room.bottom)
    guard place.shape.width > 0, place.shape.height > 0, area.width > 0, area.height > 0 else { return .zero }
    let scale = min(area.width / place.shape.width, area.height / place.shape.height)
    return CGSize(width: place.shape.width * scale, height: place.shape.height * scale)
  }

  /// How much larger than whole the picture leaves nothing of the screen free.
  private var fillingScale: CGFloat {
    max(place.screen.width / wholeSize.width, place.screen.height / wholeSize.height)
  }

  /// A picture smaller than its place stands in the middle of it, and the edges of a larger one can be drawn out from
  /// under what the screen has at its edges.
  private func centre() {
    let room = place.room
    let across = max(0, (bounds.width - room.left - room.right - contentSize.width) / 2)
    let down = max(0, (bounds.height - room.top - room.bottom - contentSize.height) / 2)
    contentInset = UIEdgeInsets(
      top: room.top + down, left: room.left + across, bottom: room.bottom + down, right: room.right + across)
  }

  func viewForZooming(in scrollView: UIScrollView) -> UIView? { pictureView }

  func scrollViewDidZoom(_ scrollView: UIScrollView) { centre() }

  /// Enlarges around the finger, or shows the whole picture again.
  @objc private func doubleTapped(_ tap: UITapGestureRecognizer) {
    guard !isEnlarged else { return setZoomScale(1, animated: true) }
    let scale = min(max(2, fillingScale), maximumZoomScale)
    let point = tap.location(in: pictureView)
    let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
    zoom(
      to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height),
      animated: true)
  }
}

private final class ActivatedImageView: UIImageView {
  var activated: () -> Void = {}

  override func accessibilityActivate() -> Bool {
    activated()
    return true
  }
}
