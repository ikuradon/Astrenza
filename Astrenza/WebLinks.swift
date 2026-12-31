import Foundation
import SafariServices
import UIKit

/// Where a page opens.
enum LinkPlace: String, CaseIterable {
  /// Over the app, in the browser iOS lends it.
  case app
  case browser
}

/// Opens every web link of the app, in a post, on a card, on a profile or in a message, as "Links" in the settings says
/// (docs/spec.md, "Links"). Callers hand it web addresses only (`HomeTextLink`): any other scheme would reach other apps.
@MainActor
struct WebLinks {
  /// True: an app on this phone that the address belongs to took it.
  let offer: @MainActor (URL) async -> Bool
  let show: @MainActor (URL) -> Void
  let handOver: @MainActor (URL) -> Void

  static let system = WebLinks(
    offer: { await UIApplication.shared.open($0, options: [.universalLinksOnly: true]) }, show: showPage,
    handOver: { UIApplication.shared.open($0) })

  static func open(_ url: URL) { Task { await system.open(url, as: .shared) } }

  func open(_ url: URL, as preferences: AppPreferences) async {
    if preferences.linkPlace == .app, preferences.linksOpenTheirApps, await offer(url) { return }
    open(url, in: preferences.linkPlace)
  }

  func open(_ url: URL, in place: LinkPlace) {
    switch place {
    case .app: show(url)
    case .browser: handOver(url)
    }
  }

  private static var topScreen: UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let window = (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?.keyWindow
    var top = window?.rootViewController
    while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
    return top
  }

  /// Closes the page open over the app.
  static func closePage() {
    if let page = topScreen as? SFSafariViewController { page.dismiss(animated: true) }
  }

  /// Over whatever is on the screen, a sheet too. Presented here and not by a view: a cell of the timeline has none of
  /// SwiftUI's environment, and a menu of UIKit's no view at all.
  private static func showPage(_ url: URL) {
    let top = topScreen
    // A second tap while the page comes in opens no second one.
    guard let top, !(top is SFSafariViewController) else { return }
    let page = SFSafariViewController(url: url)
    // A pull down closes a sheet. Its own style, `fullScreen`, has a swipe from the edge for that, but takes the screen
    // below out of the window: SwiftUI ends the tasks of the account's tabs, and Home is built anew when the page closes,
    // with what was uncovered covered again and the posts moved. In any other style the page ignores the swipe.
    page.modalPresentationStyle = .pageSheet
    top.present(page, animated: true)
  }
}
