import Resolvers
import SwiftUI
import UIKit

/// All that a finger touches in the full-screen viewer but its buttons (decision 0009): the pages with the black behind
/// them.
struct ViewerStage: UIViewRepresentable {
  let item: MediaViewerItem
  let playback: VideoPlayback?
  /// What the screen has at its edges, where no picture stands.
  let room: UIEdgeInsets
  let showsButtons: Bool
  /// The viewer closes: the picture is on its way out.
  let isLeaving: Bool
  let tell: @MainActor (ViewerStageView.Event) -> Void

  func makeUIView(context: Context) -> ViewerStageView {
    ViewerStageView(item, route: context.environment.pictureRoute, tell: tell)
  }

  func updateUIView(_ view: ViewerStageView, context: Context) {
    view.show(item, playback, room: room, showsButtons: showsButtons)
    if isLeaving { view.leave() }
  }
}

/// The viewer's pages, the recognizers and what they do. Of those that see a drag exactly one gets it: the app's own
/// pan decides with the drag's first points whether it closes the viewer or moves a video's time (`ViewerDrag`), and the
/// pages' pan waits until it said no. An enlarged picture's drags are its scroll view's, which hands one that starts at
/// its edge on to the pages by itself.
final class ViewerStageView: UIView {
  enum Event {
    /// A tap that is for the viewer's buttons.
    case tapped
    case paged(to: Int)
    /// What the finger does now; `nil`: it was lifted.
    case dragging(ViewerDrag?)
    /// It is to close.
    case closes
    /// The picture is gone.
    case left
    /// How the original of the picture at this address went, which is on the screen; nil: it is there.
    case original(of: String, OriginalProblem?)
  }

  /// Between two pages.
  private static let gap: CGFloat = 20
  let backdrop = UIView()
  private let strip = UIScrollView()
  private var pages: [Int: ViewerPage] = [:]
  private(set) var item: MediaViewerItem
  /// The page it rests at, or goes to.
  private var index: Int
  private var playback: VideoPlayback?
  private var room = UIEdgeInsets.zero
  private var showsButtons = false
  private let route: PictureRoute?
  let tell: @MainActor (Event) -> Void
  private let drag = UIPanGestureRecognizer()
  private let tap = UITapGestureRecognizer()
  private var held: ViewerDrag?
  /// From the middle of the screen to where the finger took the picture.
  private var grip = CGPoint.zero
  /// Where the video was when the finger took it.
  private var startTime = 0.0
  private var isPlacing = false
  private var hasOpened = false
  var isLeaving = false
  /// A picture's: the finger that chooses in it drags nothing else, and the one that opened it taps nothing.
  var isMenuOpen = false

  init(_ item: MediaViewerItem, route: PictureRoute?, tell: @escaping @MainActor (Event) -> Void) {
    (self.item, index, self.route, self.tell) = (item, item.index, route, tell)
    super.init(frame: .zero)
    // Black in the light too, and what the system draws on it goes by that.
    overrideUserInterfaceStyle = .dark
    backdrop.backgroundColor = .black
    strip.isPagingEnabled = true
    strip.showsHorizontalScrollIndicator = false
    strip.showsVerticalScrollIndicator = false
    strip.contentInsetAdjustmentBehavior = .never
    strip.scrollsToTop = false
    strip.delegate = self
    for view in [backdrop, strip] { addSubview(view) }
    drag.maximumNumberOfTouches = 1
    drag.addTarget(self, action: #selector(dragged))
    tap.addTarget(self, action: #selector(tapped))
    for recognizer in [drag, tap] {
      recognizer.delegate = self
      addGestureRecognizer(recognizer)
    }
    strip.panGestureRecognizer.require(toFail: drag)
    offerMenu()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  var page: ViewerPage? { pages[index] }
  var isHeld: Bool { drag.state == .began || drag.state == .changed }

  func show(_ item: MediaViewerItem, _ playback: VideoPlayback?, room: UIEdgeInsets, showsButtons: Bool) {
    // What it shows on its way out stays as it is.
    guard !isLeaving else { return }
    self.item = item
    (self.playback, self.room, self.showsButtons) = (playback, room, showsButtons)
    if item.index != index {
      // By a button, not by a finger.
      index = item.index
      let place = CGPoint(x: strip.bounds.width * CGFloat(index), y: 0)
      strip.setContentOffset(place, animated: !UIAccessibility.isReduceMotionEnabled)
    }
    makePages()
    for (number, page) in pages { fill(page, at: number) }
  }

  private func fill(_ page: ViewerPage, at number: Int) {
    let isOnScreen = number == item.index
    page.picture?.told = { [tell, address = page.media.url] in tell(.original(of: address, $0)) }
    page.show(isOnScreen: isOnScreen, isOnScreen ? playback : nil, room: room, showsButtons: showsButtons) {
      [tell] in tell(.tapped)
    }
  }

  // MARK: The pages

  override func layoutSubviews() {
    super.layoutSubviews()
    guard bounds.width > 0, bounds.height > 0 else { return }
    backdrop.frame = bounds
    let frame = bounds.insetBy(dx: -Self.gap / 2, dy: 0)
    if strip.frame != frame {
      // The phone was turned: the page stays the page.
      isPlacing = true
      strip.frame = frame
      strip.contentSize = CGSize(width: frame.width * CGFloat(item.media.count), height: frame.height)
      strip.contentOffset = CGPoint(x: frame.width * CGFloat(index), y: 0)
      isPlacing = false
      for (number, page) in pages { place(page, at: number) }
    }
    makePages()
    // The boxes in the list are known by their place in the window.
    if !hasOpened, window != nil {
      hasOpened = true
      enter()
    }
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    setNeedsLayout()
  }

  private func place(_ page: ViewerPage, at number: Int) {
    // Not its frame: it may stand as a card.
    page.bounds = CGRect(origin: .zero, size: bounds.size)
    page.center = CGPoint(x: strip.bounds.width * (CGFloat(number) + 0.5), y: bounds.midY)
  }

  /// The page that has more of the screen than any other.
  private var nearest: Int {
    guard strip.bounds.width > 0 else { return index }
    return min(max(Int((strip.contentOffset.x / strip.bounds.width).rounded()), 0), item.media.count - 1)
  }

  /// The pages beside the one on the screen are there before the finger draws them in; the others are not.
  private func makePages() {
    guard strip.bounds.width > 0 else { return }
    let wanted = max(nearest - 1, 0)...min(nearest + 1, item.media.count - 1)
    for (number, page) in pages where !wanted.contains(number) && number != index {
      page.removeFromSuperview()
      pages[number] = nil
    }
    for number in wanted where pages[number] == nil {
      let page = ViewerPage(
        item.media[number], route: route, landscape: item.landscape, drafted: item.drafted?[number])
      if let picture = page.picture { tap.require(toFail: picture.zoom.doubleTap) }
      strip.addSubview(page)
      pages[number] = page
      place(page, at: number)
      fill(page, at: number)
    }
  }

  // MARK: The taps and drags

  /// A video that waits plays, wherever it is tapped. Every other tap shows the buttons or hides them, but one on the
  /// play mark, which is there with them.
  @objc private func tapped() {
    guard !isLeaving, !isMenuOpen else { return }
    if let playback {
      if playback.phase == .still { return playback.start() }
      let place = tap.location(in: self)
      let fromMark = hypot(place.x - bounds.inset(by: room).midX, place.y - bounds.inset(by: room).midY)
      if showsButtons, playback.phase == .open, !playback.isPlaying, fromMark < ViewerVideo.markReach {
        return playback.play()
      }
    }
    tell(.tapped)
  }

  override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
    guard recognizer === drag else { return super.gestureRecognizerShouldBegin(recognizer) }
    // Not from between two pages.
    guard !isLeaving, !isMenuOpen, abs(strip.contentOffset.x - strip.bounds.width * CGFloat(index)) < 1 else {
      return false
    }
    held = ViewerDrag(
      towards: drag.translation(in: self), isEnlarged: page?.isEnlarged ?? false, hasPages: item.media.count > 1,
      hasTime: playback?.phase == .open && playback?.length != nil)
    return held != nil
  }

  @objc private func dragged() {
    switch held {
    case .close: carry()
    case .time: moveTime()
    case nil: break
    }
  }

  private func carry() {
    guard let page else { return }
    switch drag.state {
    case .began:
      // It may still be on its way back from the drag before.
      let place = page.layer.presentation()?.affineTransform() ?? .identity
      drag.setTranslation(CGPoint(x: place.tx, y: place.ty), in: self)
      let finger = drag.location(in: self)
      grip = CGPoint(x: finger.x - place.tx - bounds.midX, y: finger.y - place.ty - bounds.midY)
      stopMoving()
      follow(page)
      tell(.dragging(.close))
    case .changed: follow(page)
    case .ended
    where ViewerDrag.closes(
      after: drag.translation(in: self).y, speed: drag.velocity(in: self).y, height: bounds.height):
      tell(.closes)
    default:
      comeBack()
    }
  }

  private func follow(_ page: ViewerPage) {
    let move = drag.translation(in: self)
    let scale = UIAccessibility.isReduceMotionEnabled ? 1 : ViewerDrag.scale(after: move.y, height: bounds.height)
    // What the finger took stays under it.
    page.transform = CGAffineTransform(
      translationX: move.x + (1 - scale) * grip.x, y: move.y + (1 - scale) * grip.y
    ).scaledBy(x: scale, y: scale)
    if let shown = page.shown { page.cut(to: shown, radius: min(16, abs(move.y) / 4)) }
    backdrop.alpha = ViewerDrag.darkness(after: move.y, height: bounds.height)
  }

  private func moveTime() {
    guard let playback else { return }
    switch drag.state {
    case .began:
      startTime = playback.time
      playback.beginMove()
      tell(.dragging(.time))
    case .changed:
      let move = drag.translation(in: self).x
      playback.move(
        to: startTime + ViewerDrag.seconds(for: move, width: bounds.width, length: playback.length ?? 0))
    default:
      playback.endMove()
      tell(.dragging(nil))
    }
  }

  /// VoiceOver's two fingers.
  override func accessibilityPerformEscape() -> Bool {
    tell(.closes)
    return true
  }
}

extension ViewerStageView: UIScrollViewDelegate {
  func scrollViewDidScroll(_ scrollView: UIScrollView) {
    if !isPlacing { makePages() }
  }

  func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { rest() }

  func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
    if !decelerate { rest() }
  }

  func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { rest() }

  func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { rest() }

  /// Only the page that came to rest is the viewer's: a video goes on while the finger only looks at the next one.
  private func rest() {
    guard nearest != index, !isLeaving else { return }
    index = nearest
    tell(.paged(to: index))
  }
}

extension ViewerStageView: UIGestureRecognizerDelegate {
  /// The app's own get no touch they have no use for, so nothing waits for them: an enlarged picture's drags, and the
  /// button of a video that cannot be played.
  func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
    recognizer === drag ? page?.isEnlarged != true : playback?.phase != .failed
  }

  /// Over the composer the viewer lies in a sheet, and a drag would take that along: by the sheet's own pan, and by the
  /// picture's, which begins in a sheet although it has nothing to scroll. Both wait. An enlarged picture's does not:
  /// `drag` gets no touch then.
  func gestureRecognizer(
    _ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer
  ) -> Bool {
    recognizer === drag && other is UIPanGestureRecognizer
  }
}
