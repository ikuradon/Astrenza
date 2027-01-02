import AstrenzaDesign
import SwiftUI
import TimelineSources
import UIKit

/// Takes the tab bar away while a finger, or the swing it gave, moves a list, and brings it back once the list rests
/// (docs/spec.md, "Tabs"; decision 0022).
///
/// The bar goes by its own transform: that changes no safe area and no inset, so nothing in a list moves for it (TL-1).
/// And frame by frame, not by an animation of UIKit's: a view that one moves takes its taps where it is going, and this
/// one has to take them where it is seen.
@MainActor
final class BarFold {
  /// A list rests this long before the bar comes back: from one swipe to the next it stays away.
  static let pause = 0.25
  /// The bar's shadow reaches this far over it.
  private static let shadow: CGFloat = 20

  /// The controller of the bar, once a tab was shown.
  weak var controller: UITabBarController?
  private let isWanted: @MainActor () -> Bool
  private let fades: @MainActor () -> Bool
  private let frames: any TimelineFrameDriver
  private weak var list: UIScrollView?
  /// How much of its way the bar has gone: 0 in its place, 1 out of sight.
  private var gone: CGFloat = 0
  private var goes = false
  private var rested: Double?
  private var last: Double?

  init(
    frames: any TimelineFrameDriver = DisplayLinkFrameDriver(),
    isWanted: @escaping @MainActor () -> Bool = BarFold.isChosen,
    fades: @escaping @MainActor () -> Bool = { UIAccessibility.isReduceMotionEnabled }
  ) {
    (self.frames, self.isWanted, self.fades) = (frames, isWanted, fades)
  }

  isolated deinit { frames.stop() }

  /// Whoever is read the screen, or goes through it by a switch, needs the tabs where they are.
  private static func isChosen() -> Bool {
    AppPreferences.shared.takesBarAway && !UIAccessibility.isVoiceOverRunning
      && !UIAccessibility.isSwitchControlRunning
  }

  /// A list has another offset. What the app does to it itself moves no bar.
  func moved(_ list: UIScrollView) {
    // One in a sheet stands over no bar.
    guard Self.isMoved(list), isWanted(), let screen = controller?.view, list.isDescendant(of: screen) else { return }
    self.list = list
    // One that runs already goes on.
    frames.start { [weak self] in self?.step(at: $0) }
  }

  private static func isMoved(_ list: UIScrollView) -> Bool {
    list.window != nil && (list.isDragging || list.isDecelerating)
  }

  private func step(at now: Double) {
    let passed = max(0, now - (last ?? now))
    last = now
    if let list, Self.isMoved(list), isWanted() {
      (goes, rested) = (true, nil)
    } else if goes {
      let since = rested ?? now
      (goes, rested) = (now - since < Self.pause, since)
    }
    let before = gone
    gone = min(max(gone + (goes ? 1 : -1) * passed / Motion.move.seconds, 0), 1)
    if gone != before { place() }
    if !goes, gone == 0 { end() }
  }

  private func place() {
    // On an iPad the tabs stand at the top.
    guard let controller, let screen = controller.view, controller.tabBar.center.y > screen.bounds.midY else { return }
    let bar = controller.tabBar
    // The phone was turned, or a screen without the bar was opened: a frame that iOS sets on a view with a transform
    // leaves it above its place.
    let middle = screen.bounds.maxY - bar.bounds.height / 2
    if bar.center.y < middle { bar.center.y = middle }
    if fades() {
      bar.transform = .identity
      bar.alpha = 1 - gone
    } else {
      bar.alpha = 1
      let way = bar.bounds.height + Self.shadow
      bar.transform = gone == 0 ? .identity : CGAffineTransform(translationX: 0, y: gone * gone * (3 - 2 * gone) * way)
    }
  }

  private func end() {
    frames.stop()
    (last, rested, list) = (nil, nil, nil)
  }
}

extension EnvironmentValues {
  /// Nil in lists that stand over no tab bar.
  @Entry var barFold: BarFold?
}

extension View {
  /// The tab bar goes away while this list moves, one that SwiftUI draws. The timelines say it themselves
  /// (`CollectionTimelineController`).
  func takesBarAway() -> some View { modifier(TakesBarAway()) }
}

private struct TakesBarAway: ViewModifier {
  @Environment(\.barFold) private var fold

  func body(content: Content) -> some View {
    content.background { if let fold { ListWatch(fold: fold).accessibilityHidden(true) } }
  }
}

/// SwiftUI hands nobody the view behind its list: it is looked for around this one, which lies behind it.
private struct ListWatch: UIViewRepresentable {
  let fold: BarFold

  func makeUIView(context: Context) -> WatchView { WatchView(fold) }
  func updateUIView(_ view: WatchView, context: Context) { view.find() }

  final class WatchView: UIView {
    private let fold: BarFold
    private weak var list: UICollectionView?
    private var watch: NSKeyValueObservation?

    init(_ fold: BarFold) {
      self.fold = fold
      super.init(frame: .zero)
      isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      find()
    }

    /// Once this update is over: SwiftUI makes the list in it.
    func find() {
      Task { [weak self] in
        guard let self, let list = listAround(), list !== self.list else { return }
        self.list = list
        watch = list.observe(\.contentOffset) { [fold] list, _ in MainActor.assumeIsolated { fold.moved(list) } }
      }
    }
  }
}
