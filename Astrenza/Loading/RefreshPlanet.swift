import SwiftUI
import UIKit

extension UIRefreshControl {
  /// Draws the planet in place of the control's spinner. The gesture, the control's size and its times stay UIKit's:
  /// the planet lies in the control and changes nothing of it, so no row stands anywhere else. `isOnPicture`: the
  /// control lies over one, on which the app's accent colour may be lost.
  func showPlanet(isOnPicture: @escaping @MainActor () -> Bool = { false }) {
    guard !subviews.contains(where: { $0 is RefreshPlanetView }) else { return }
    tintColor = .clear
    addSubview(RefreshPlanetView(frame: bounds, isOnPicture: isOnPicture))
  }
}

extension View {
  /// Draws the planet in the control of this list's `.refreshable` too, so that a pull looks the same in every list.
  /// SwiftUI hands nobody that control. It is looked for in the views this list is made of, and where there is none the
  /// system's spinner stays. It comes after the list's `accessibilityIdentifier`, which would name the search too.
  func refreshesWithPlanet() -> some View { background { RefreshControlFinder().accessibilityHidden(true) } }
}

private struct RefreshControlFinder: UIViewRepresentable {
  func makeUIView(context: Context) -> FinderView { FinderView() }

  func updateUIView(_ view: FinderView, context: Context) { view.find() }

  final class FinderView: UIView {
    override func didMoveToWindow() {
      super.didMoveToWindow()
      isUserInteractionEnabled = false
      find()
    }

    /// Once this update is over: SwiftUI gives the list its control in it.
    func find() {
      Task { [weak self] in
        var around = self?.superview
        while let view = around {
          if let control = Self.control(in: view) { return control.showPlanet() }
          // Beyond the screen's own view another one's list could be found.
          around = view.next is UIViewController ? nil : view.superview
        }
      }
    }

    private static func control(in view: UIView) -> UIRefreshControl? {
      if let control = (view as? UIScrollView)?.refreshControl { return control }
      return view.subviews.lazy.compactMap(control).first
    }
  }
}

/// The planet in a refresh control: it comes with the pull, and turns while it shows. UIKit moves the control with the
/// pull and hides it at rest, and that is all this looks at.
private final class RefreshPlanetView: UIView {
  private let planet = LoadingPlanetView(size: .regular)
  private let isOnPicture: @MainActor () -> Bool
  private var watches: [NSKeyValueObservation] = []

  init(frame: CGRect, isOnPicture: @escaping @MainActor () -> Bool) {
    self.isOnPicture = isOnPicture
    super.init(frame: frame)
    autoresizingMask = [.flexibleWidth, .flexibleHeight]
    isUserInteractionEnabled = false
    // The control says itself what it does.
    accessibilityElementsHidden = true
    planet.isHidden = true
    addSubview(planet)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func didMoveToSuperview() {
    super.didMoveToSuperview()
    watches = []
    guard let control = superview as? UIRefreshControl else { return }
    let follow: @Sendable () -> Void = { [weak self] in MainActor.assumeIsolated { self?.follow() } }
    watches = [
      control.observe(\.frame) { _, _ in follow() }, control.observe(\.isHidden) { _, _ in follow() },
    ]
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    planet.center = CGPoint(x: bounds.midX, y: bounds.midY)
    follow()
  }

  /// The control lies above the list's top by as much as it was pulled. The rows uncover the planet, which may show
  /// through them, so it comes only with the second half of the control's height.
  private func follow() {
    guard let control = superview as? UIRefreshControl else { return }
    let half = max(control.bounds.height / 2, 1)
    let shown = min(max((-control.frame.minY - half) / half, 0), 1)
    planet.alpha = shown
    // Not the control's, which is clear.
    planet.tintColor = isOnPicture() ? .white : .accent
    planet.isHidden = control.isHidden || shown <= 0
  }
}
