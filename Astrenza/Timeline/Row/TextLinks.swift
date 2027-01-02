import Foundation
import HomeTimeline
import UIKit

/// A web link in the text of a post or a message.
struct TextLink: Hashable {
  /// As the text shows it.
  let label: String
  let url: URL

  /// A menu is no list of hundreds: a text may have that many.
  private static let limit = 20

  /// Each once, in the text's order.
  static func all(in runs: [HomeTextRun]) -> [TextLink] {
    var links: [TextLink] = []
    for case .link(let label, let address) in runs where links.count < limit {
      guard let url = page(at: address) else { continue }
      if !links.contains(where: { $0.url == url }) { links.append(TextLink(label: label, url: url)) }
    }
    return links
  }

  /// The page to open; nil for what is no web address.
  static func page(at address: String) -> URL? {
    guard let url = URL(string: address), case .web(let page) = HomeTextLink(url) else { return nil }
    return page
  }
}

extension PostMenuItem {
  /// For the links of a text: open one where "Links" in the settings does not, and copy one. With several, each of the
  /// two asks which.
  @MainActor static func links(_ links: [TextLink]) -> [PostMenuItem] {
    let other: LinkPlace = AppPreferences.shared.linkPlace == .app ? .browser : .app
    let opens =
      other == .browser ? String(localized: "Open link in browser") : String(localized: "Open link in Astrenza")
    return [
      item(opens, "arrow.up.right.square", links) { WebLinks.system.open($0, in: other) },
      item(String(localized: "Copy link"), "document.on.clipboard", links) {
        UIPasteboard.general.string = $0.absoluteString
      },
    ].compactMap(\.self)
  }

  /// A link card's: its page opens as at a tap, or the other way, and its address is copied or shared. `label`: the
  /// address as the post has it.
  @MainActor static func linkCard(_ page: URL, label: String, writer: AccountWriter) -> [[PostMenuItem]] {
    let open = PostMenuItem(title: String(localized: "Open link"), symbol: "safari") { WebLinks.open(page) }
    let share = PostMenuItem(title: String(localized: "Share"), symbol: "square.and.arrow.up") {
      writer.sharing = SharedAddress(text: page.absoluteString)
    }
    return [[open] + links([TextLink(label: label, url: page)]) + [share]]
  }

  @MainActor private static func item(
    _ title: String, _ symbol: String, _ links: [TextLink], does tap: @escaping @MainActor (URL) -> Void
  ) -> PostMenuItem? {
    guard let first = links.first else { return nil }
    guard links.count > 1 else { return PostMenuItem(title: title, symbol: symbol) { tap(first.url) } }
    return PostMenuItem(
      title: title, symbol: symbol,
      children: links.map { link in PostMenuItem(title: link.label, symbol: "link") { tap(link.url) } })
  }

  /// The last entry of every menu in developer mode; nil without it.
  @MainActor static func showEvent(_ show: @escaping @MainActor () -> Void) -> PostMenuItem? {
    guard AppPreferences.shared.developerMode else { return nil }
    return PostMenuItem(title: String(localized: "Show event"), symbol: "curlybraces", perform: show)
  }
}
