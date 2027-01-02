import AstrenzaDesign
import SafariServices
import UIKit

/// A web page over the app, in a window of its own above the app's (docs/spec.md, "Links"; decision 0015). iOS gives the
/// page its swipe from the left edge in its own style alone, `fullScreen`, and that one takes the screen below out of its
/// window: here an empty one. The app's stays whole, and shows while the page is drawn away.
final class PageWindow: UIWindow {
  /// The one that is open, also while its page still comes or goes.
  private(set) static var shown: PageWindow?

  /// The app's window, which takes the keyboard again when the page is gone.
  private weak var below: UIWindow?
  /// Where VoiceOver was in it.
  private let focus = UIAccessibility.focusedElement(using: .notificationVoiceOver)

  static func show(_ url: URL, over window: UIWindow) {
    // A second tap while the page comes in opens no second one.
    guard shown == nil, let scene = window.windowScene else { return }
    let page = PageWindow(over: window, in: scene)
    shown = page
    page.rootViewController = PageGround(SFSafariViewController(url: url)) { [weak page] in page?.isOver() }
    page.makeKeyAndVisible()
  }

  private init(over window: UIWindow, in scene: UIWindowScene) {
    below = window
    super.init(windowScene: scene)
    windowLevel = .normal + 1
    // What was chosen under "Display" stands on the app's window only (`WindowLook`).
    overrideUserInterfaceStyle = window.overrideUserInterfaceStyle
    if window.traitOverrides.contains(UITraitPreferredContentSizeCategory.self) {
      traitOverrides.preferredContentSizeCategory = window.traitOverrides.preferredContentSizeCategory
    }
    traitOverrides.accent = window.traitCollection.accent
    tintColor = .appAccent
    // VoiceOver reads every window of the app, covered or not.
    accessibilityViewIsModal = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func close() { rootViewController?.dismiss(animated: true) }

  /// VoiceOver's two-finger scrub.
  override func accessibilityPerformEscape() -> Bool {
    close()
    return true
  }

  private func isOver() {
    below?.makeKey()
    isHidden = true
    Self.shown = nil
    UIAccessibility.post(notification: .screenChanged, argument: focus)
  }
}

/// What the page is presented over: nothing that can be seen. It appears once before the page and once more when the page
/// is gone, whatever closed it. A swipe given up half way lets it appear neither time.
private final class PageGround: UIViewController {
  private var page: SFSafariViewController?
  private let isOver: () -> Void

  init(_ page: SFSafariViewController, isOver: @escaping () -> Void) {
    self.page = page
    self.isOver = isOver
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    guard let page else { return isOver() }
    self.page = nil
    present(page, animated: true)
  }
}
