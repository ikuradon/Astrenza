import AVFoundation
import HTTPFetch
import HomeTimeline
import NostrKit
import ResolverCore
import Resolvers
import SwiftUI
import UIKit

/// One picture or video of the viewer, as large as the screen. As a card (`cut`, `put`) it shows nothing but the picture
/// itself, not the empty screen around it.
final class ViewerPage: UIView {
  let media: HomeMedia
  /// `nil`: a video.
  let picture: ViewerPicture?
  private var video: (UIView & UIContentView)?
  private var playback: VideoPlayback?
  private var room = UIEdgeInsets.zero
  private let card = UIView()

  init(_ media: HomeMedia, route: PictureRoute?, landscape: PublicKey? = nil, drafted: DecodedImage? = nil) {
    self.media = media
    picture = media.isVideo ? nil : ViewerPicture(media, route: route, landscape: landscape, drafted: drafted)
    super.init(frame: .zero)
    card.backgroundColor = .black
    card.layer.cornerCurve = .continuous
    if let picture { addSubview(picture) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func layoutSubviews() {
    super.layoutSubviews()
    (picture ?? video)?.frame = bounds
  }

  /// `isOnScreen`: it is the page the viewer is at, not one beside it.
  func show(
    isOnScreen: Bool, _ playback: VideoPlayback?, room: UIEdgeInsets, showsButtons: Bool,
    toggleButtons: @escaping @MainActor () -> Void
  ) {
    self.room = room
    accessibilityElementsHidden = !isOnScreen
    if let picture {
      picture.room = room
      picture.zoom.activated = toggleButtons
      picture.isOnScreen = isOnScreen
      return
    }
    self.playback = isOnScreen ? playback : nil
    let content = UIHostingConfiguration {
      ViewerVideo(
        media: media, playback: self.playback, room: EdgeInsets(room), showsButtons: showsButtons,
        toggleButtons: toggleButtons)
    }
    .margins(.all, 0)
    if let video {
      video.configuration = content
    } else {
      let view = content.makeContentView()
      // It is drawn only, but for the button of a video that cannot be played.
      view.backgroundColor = .clear
      video = view
      addSubview(view)
      setNeedsLayout()
    }
  }

  var isEnlarged: Bool { picture?.zoom.isEnlarged ?? false }

  /// Where the picture or the video stands on the page, without the empty screen around it. `nil`: nothing is there.
  var shown: CGRect? {
    layoutIfNeeded()
    if let picture { return picture.shown }
    let shape = playback?.shape ?? media.shape ?? ViewerVideo.usualShape
    return AVMakeRect(aspectRatio: CGSize(width: shape, height: 1), insideRect: bounds.inset(by: room))
  }

  // MARK: The card

  /// The empty screen around the picture is no part of the card, and its corners are round.
  func cut(to rect: CGRect, radius: CGFloat) {
    (card.frame, card.layer.cornerRadius) = (rect, radius)
    if mask == nil { mask = card }
  }

  func makeWhole() {
    transform = .identity
    mask = nil
  }

  /// As a list's box shows it: the middle of the picture fills `box`, and the rest is cut off.
  func put(into box: CGRect, shown: CGRect, radius: CGFloat) {
    let scale = max(box.width / shown.width, box.height / shown.height)
    transform = CGAffineTransform(
      translationX: box.midX - bounds.midX - scale * (shown.midX - bounds.midX),
      y: box.midY - bounds.midY - scale * (shown.midY - bounds.midY)
    ).scaledBy(x: scale, y: scale)
    let size = CGSize(width: box.width / scale, height: box.height / scale)
    cut(
      to: CGRect(
        x: shown.midX - size.width / 2, y: shown.midY - size.height / 2, width: size.width, height: size.height),
      radius: radius / scale)
  }
}

extension HomeMedia {
  /// Its width by its height, when that is known before it is there.
  var shape: CGFloat? { size.map { CGFloat($0.width) / CGFloat($0.height) } }
}

extension EdgeInsets {
  fileprivate init(_ insets: UIEdgeInsets) {
    self.init(top: insets.top, leading: insets.left, bottom: insets.bottom, trailing: insets.right)
  }
}
