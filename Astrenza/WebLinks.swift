import Foundation
import HomeTimeline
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

  /// The page that shows what a NIP-19 code names on the web, on the site chosen for articles or the one for posts.
  static func page(of code: String, as preferences: AppPreferences = .shared) -> URL? {
    (WebViewer.isArticle(code) ? preferences.articlePages : preferences.postPages).page(of: code)
  }

  /// Closes the page open over the app, and at once: something else is being opened below, and the card the page would fly
  /// into is on its way out (`AppModel.closeSheets`).
  static func closePage() { PageWindow.shown?.close(animated: false) }

  /// Over whatever is on the screen, a sheet too. Opened here and not by a view: a cell of the timeline has none of
  /// SwiftUI's environment, and a menu of UIKit's no view at all.
  private static func showPage(_ url: URL) {
    if let window { PageWindow.show(url, over: window) }
  }

  /// The one the user is at.
  static var window: UIWindow? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    return (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?.keyWindow
  }
}
