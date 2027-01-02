import Testing
import TimelineSources
import UIKit

@testable import Astrenza

/// The tab bar makes room while a list moves (docs/spec.md, "Tabs"; decision 0022).
@MainActor @Suite(.serialized)
struct BarFoldTests {
  /// As a finger moves it: a test has none.
  private final class MovedList: UIScrollView {
    var isHeld = false
    override var isDragging: Bool { isHeld }
  }

  private final class Frames: TimelineFrameDriver {
    private(set) var tick: (@MainActor (Double) -> Void)?
    var isResting = false
    func start(_ tick: @escaping @MainActor (Double) -> Void) { if self.tick == nil { self.tick = tick } }
    func stop() { tick = nil }
  }

  /// A list over a bar, in a window of its own.
  @MainActor
  private final class Screen {
    let list = MovedList()
    let controller = UITabBarController()
    let fold: BarFold
    private let frames = Frames()
    private let window: UIWindow
    private var now = 100.0
    let place: CGRect

    init(isWanted: Bool = true, fades: Bool = false) throws {
      fold = BarFold(frames: frames, isWanted: { isWanted }, fades: { fades })
      let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      window = UIWindow(windowScene: scene)
      let first = UIViewController()
      list.frame = CGRect(x: 0, y: 0, width: 300, height: 600)
      list.contentSize = CGSize(width: 300, height: 6000)
      first.view.addSubview(list)
      controller.tabs = [
        UITab(title: "One", image: nil, identifier: "one") { _ in first },
        UITab(title: "Two", image: nil, identifier: "two") { _ in UIViewController() },
      ]
      window.rootViewController = controller
      window.isHidden = false
      controller.view.layoutIfNeeded()
      place = controller.tabBar.frame
      fold.controller = controller
    }

    func close() {
      window.isHidden = true
      window.rootViewController = nil
    }

    var bar: UITabBar { controller.tabBar }
    var isRunning: Bool { frames.tick != nil }
    var insets: [UIEdgeInsets] { [list.safeAreaInsets, list.adjustedContentInset, controller.view.safeAreaInsets] }

    /// Of a touch on its tabs, where they are drawn.
    var takesTouch: Bool {
      let tabs = CGPoint(x: bar.frame.midX, y: bar.frame.minY + 30)
      return window.hitTest(window.convert(tabs, from: bar.superview), with: nil)?.isDescendant(of: bar) == true
    }

    func moves(_ isHeld: Bool) {
      list.isHeld = isHeld
      fold.moved(list)
    }

    func run(_ seconds: Double, _ each: () -> Void = {}) {
      for _ in 0..<Int(seconds * 60) {
        now += 1.0 / 60
        frames.tick?(now)
        each()
      }
    }
  }

  @Test func itGoesWhileTheListMovesAndNoInsetChanges() throws {
    let screen = try Screen()
    defer { screen.close() }
    let insets = screen.insets
    screen.moves(true)
    var drawn: [CGFloat] = []
    screen.run(0.15) {
      drawn.append(screen.bar.frame.minY)
      #expect(screen.insets == insets)
      #expect(screen.takesTouch, "\(screen.bar.frame)")
    }
    #expect(drawn == drawn.sorted() && drawn.last ?? 0 > screen.place.minY + 10, "\(drawn)")
    screen.run(1)
    #expect(screen.bar.frame.minY >= screen.controller.view.bounds.maxY && screen.insets == insets)
    // Not between two swipes.
    screen.moves(false)
    screen.run(BarFold.pause / 2)
    #expect(screen.bar.frame.minY >= screen.controller.view.bounds.maxY)
    screen.run(1)
    #expect(screen.bar.frame == screen.place && screen.insets == insets && !screen.isRunning)
  }

  /// The phone is turned, or a conversation opened, while the bar is away: iOS sets its frame.
  @Test func itIsInItsPlaceAgainWhateverIOSDidMeanwhile() throws {
    let screen = try Screen()
    defer { screen.close() }
    screen.moves(true)
    screen.run(1)
    screen.bar.frame = screen.place
    screen.moves(false)
    screen.run(1)
    #expect(screen.bar.frame == screen.place)
  }

  @Test func underReduceMotionItFades() throws {
    let screen = try Screen(fades: true)
    defer { screen.close() }
    screen.moves(true)
    screen.run(0.1)
    #expect(screen.bar.frame == screen.place && (0.1..<0.9).contains(screen.bar.alpha) && screen.takesTouch)
    screen.run(1)
    #expect(screen.bar.alpha == 0 && !screen.takesTouch)
    screen.moves(false)
    screen.run(1)
    #expect(screen.bar.alpha == 1)
  }

  @Test func itStaysWhereNobodyWantsItAway() throws {
    let screen = try Screen(isWanted: false)
    defer { screen.close() }
    screen.moves(true)
    screen.run(1)
    #expect(screen.bar.frame == screen.place && !screen.isRunning)
  }
}
