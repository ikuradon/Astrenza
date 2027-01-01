import SwiftUI
import Testing
import UIKit

@testable import Astrenza

/// A tap on the tab that is shown, over a list that SwiftUI draws (docs/spec.md, "Tabs"): to its top, and at the top back.
@MainActor @Suite(.hangCap)
struct ListTabTapTests {
  /// Whoever reads on from the top is not taken back to a place from before.
  @Test func aPlaceIsForgottenOnceTheReaderScrollsOn() async throws {
    let shown = try await ShownList()
    defer { shown.close() }
    let list = shown.list
    list.contentOffset.y = 900
    #expect(await shown.tap() == 0)
    #expect(await shown.tap() == 900)
    #expect(await shown.tap() == 0)

    list.isTouched = true
    for place in [200, 400, 0] { list.contentOffset.y = CGFloat(place) }
    list.isTouched = false
    #expect(await shown.tap() == nil, "back to a place from before")
    list.contentOffset.y = 300
    #expect(await shown.tap() == 0)
    #expect(await shown.tap() == 300)
  }

  /// A second tap while the list is on its way leaves the place where the reader was, not where the list passes.
  @Test func aTapOnTheWayIsNoPlaceOfTheReader() async throws {
    let shown = try await ShownList()
    defer { shown.close() }
    shown.list.contentOffset.y = 900
    #expect(await shown.tap(passing: 500) == 0)
    #expect(await shown.tap() == 0)
    #expect(await shown.tap(passing: 400) == 900)
    #expect(await shown.tap() == 0)
    #expect(await shown.tap() == 900)
  }
}

/// The list on the screen, and the taps on its tab.
@MainActor
private final class ShownList {
  let list = HeldList()
  private let taps = TabTaps()
  private let window: UIWindow

  init() async throws {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    window = UIWindow(windowScene: scene)
    window.rootViewController = UIHostingController(rootView: Shown(list: list).refreshesOnPull(taps: taps) {})
    window.isHidden = false
    // Found, it has the control that keeps a sheet where it is.
    await eventually { taps.list != nil && list.refreshControl != nil && list.bounds.height > 0 }
  }

  func close() { window.isHidden = true }

  /// Taps the tab. Where the list goes for it, `nil` when it stays; it arrives there, or is `passing` a place on the way.
  func tap(passing place: CGFloat? = nil) async -> CGFloat? {
    list.goal = nil
    taps.list?.tabTapped()
    // The way begins once the tap is over.
    for _ in 0..<5 { await Task.yield() }
    guard let goal = list.goal else { return nil }
    list.contentOffset.y = place ?? goal
    list.isOnItsWay = place != nil
    return goal
  }

  private struct Shown: UIViewRepresentable {
    let list: HeldList
    func makeUIView(context: Context) -> HeldList { list }
    func updateUIView(_ view: HeldList, context: Context) {}
  }
}

/// A list of 5,000 points that goes only where the test moves it.
private final class HeldList: UICollectionView {
  var isTouched = false
  var isOnItsWay = false
  /// Where the last animated scroll goes.
  var goal: CGFloat?

  init() {
    super.init(frame: .zero, collectionViewLayout: UICollectionViewLayout())
    contentInsetAdjustmentBehavior = .never
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override var contentSize: CGSize {
    get { CGSize(width: 300, height: 5_000) }
    set {}
  }
  override var isTracking: Bool { isTouched }
  override var isScrollAnimating: Bool { isOnItsWay }

  override func setContentOffset(_ offset: CGPoint, animated: Bool) {
    guard animated else { return super.setContentOffset(offset, animated: false) }
    (goal, isOnItsWay) = (offset.y, true)
  }
}
