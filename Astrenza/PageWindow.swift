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
    let web = WebPage(url: url)
    web.card = { [weak window] in window.flatMap { PressAnchorView.frame(ofLink: url, in: $0) } }
    page.rootViewController = PageGround(web) { [weak page] in page?.isOver() }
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

  /// What iOS opened over the page, as its share sheet, would go instead of it: then both go together.
  func close(animated: Bool = true) {
    let page = rootViewController?.presentedViewController
    (page?.presentedViewController == nil ? page : rootViewController)?.dismiss(animated: animated)
  }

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

/// The page iOS lends the app. iOS calls `dismiss` for its button and for its swipe alike: led by a finger the page goes
/// as iOS draws it, and else it flies (`PageFlight`). Not by a `transitioningDelegate` of the app's: that takes the swipe
/// away.
final class WebPage: SFSafariViewController {
  /// Where the card it was opened from is now; nil: not in sight.
  var card: @MainActor () -> CGRect? = { nil }
  private var isFlying = false

  override func dismiss(animated: Bool, completion: (() -> Void)? = nil) {
    // On its way out already: a second tap on the button.
    guard !isFlying else { return }
    guard animated, viewIfLoaded?.window != nil, !isBeingPresented, !isBeingDismissed, presentedViewController == nil,
      !isLedByAFinger
    else { return super.dismiss(animated: animated, completion: completion) }
    isFlying = true
    // Through what presented it: if something came over the page meanwhile, `super.dismiss` would close that alone, and a
    // page nobody sees would stay over the app.
    PageFlight.fly(view, to: card()) { [presentingViewController] in
      presentingViewController?.dismiss(animated: false, completion: completion)
    }
  }

  /// iOS gives its own animation to the finger that swipes, and to nothing else.
  private var isLedByAFinger: Bool {
    guard let iOS = transitioningDelegate, let animation = iOS.animationController?(forDismissed: self) else {
      return false
    }
    return iOS.interactionControllerForDismissal?(using: animation) != nil
  }
}

/// What the page is presented over: nothing that can be seen. It appears once before the page and once more when the page
/// is gone, whatever closed it. A swipe given up half way lets it appear neither time.
private final class PageGround: UIViewController {
  private var page: WebPage?
  private let isOver: () -> Void

  init(_ page: WebPage, isOver: @escaping () -> Void) {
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
