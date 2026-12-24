import HTTPFetch
import SwiftUI
import UIKit

/// A picture that a pinch or a double tap enlarges and a finger moves (decision 0009): `UIScrollView`'s zoom, over the
/// whole screen, so an enlarged picture goes under the viewer's buttons. At rest it stands whole between them (`room`).
/// A picture that comes later with more detail takes this one's place as it stands.
struct ZoomedPicture: UIViewRepresentable {
  let picture: DecodedImage
  let label: String
  /// What the buttons and the screen's edges take.
  let room: EdgeInsets

  func makeUIView(context: Context) -> PictureZoomView { PictureZoomView() }

  func updateUIView(_ view: PictureZoomView, context: Context) {
    view.show(
      picture, label: label,
      room: UIEdgeInsets(top: room.top, left: room.leading, bottom: room.bottom, right: room.trailing))
  }
}

final class PictureZoomView: UIScrollView, UIScrollViewDelegate {
  /// What the picture's place comes from: only another one makes it whole again.
  private struct Place: Equatable {
    var screen = CGSize.zero
    var room = UIEdgeInsets.zero
    /// The source's shape, not the decode's, whose sides are rounded: a sharper one does not move it.
    var shape = CGSize.zero
  }

  private let pictureView = UIImageView()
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
    pictureView.accessibilityIdentifier = "media.viewer.picture"
    addSubview(pictureView)
    let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
    doubleTap.numberOfTapsRequired = 2
    addGestureRecognizer(doubleTap)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ picture: DecodedImage, label: String, room: UIEdgeInsets) {
    pictureView.image = UIImage(cgImage: picture.cgImage)
    pictureView.accessibilityLabel = label
    pixelWidth = CGFloat(picture.pixelWidth)
    place.room = room
    place.shape = CGSize(width: picture.sourceWidth, height: picture.sourceHeight)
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

  /// The picture as large as it fits between the buttons.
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
  /// under the buttons.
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
    guard zoomScale <= 1.01 else { return setZoomScale(1, animated: true) }
    let scale = min(max(2, fillingScale), maximumZoomScale)
    let point = tap.location(in: pictureView)
    let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
    zoom(
      to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height),
      animated: true)
  }
}
