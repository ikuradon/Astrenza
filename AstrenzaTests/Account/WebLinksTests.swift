import Foundation
import HomeTimeline
import Testing

@testable import Astrenza

/// Where a tap on a link leads (docs/spec.md, "Links").
@MainActor
struct WebLinksTests {
  private let page = URL(string: "https://example.com/page") ?? URL(filePath: "/")

  private final class Log { var steps: [String] = [] }

  private func opened(
    _ place: LinkPlace, inTheirApps: Bool = false, hasApp: Bool = false
  ) async -> [String] {
    let preferences = AppPreferences(store: MemoryPreferences())
    (preferences.linkPlace, preferences.linksOpenTheirApps) = (place, inTheirApps)
    let log = Log()
    let links = WebLinks(
      offer: { _ in
        log.steps.append("app")
        return hasApp
      }, show: { _ in log.steps.append("here") }, handOver: { _ in log.steps.append("browser") })
    await links.open(page, as: preferences)
    return log.steps
  }

  @Test func aLinkOpensWhereTheSettingsSay() async {
    #expect(await opened(.app) == ["here"])
    #expect(await opened(.browser) == ["browser"])
    // Its app comes first, and without one the page opens as if nothing had been asked.
    #expect(await opened(.app, inTheirApps: true, hasApp: true) == ["app"])
    #expect(await opened(.app, inTheirApps: true) == ["app", "here"])
    // iOS itself gives it to its app then.
    #expect(await opened(.browser, inTheirApps: true, hasApp: true) == ["browser"])
  }

  /// The codes are made up and name nothing.
  @Test func aPostAndAnArticleOpenOnTheSitesChosenForThem() {
    let preferences = AppPreferences(store: MemoryPreferences())
    func pages() -> [String?] {
      ["nostr:nevent1made0up0post", "nostr:naddr1made0up0article"].map {
        WebLinks.page(of: $0, as: preferences)?.absoluteString
      }
    }
    #expect(pages() == ["https://njump.me/nevent1made0up0post", "https://njump.me/naddr1made0up0article"])
    preferences.postPages.viewer = .primal
    preferences.articlePages = WebPages(viewer: .own, address: "example.com/read")
    #expect(pages() == ["https://primal.net/e/nevent1made0up0post", "https://example.com/read/naddr1made0up0article"])
    // "Open in browser" leads somewhere while the address is being typed.
    preferences.articlePages.address = "http://example"
    #expect(pages().last == "https://njump.me/naddr1made0up0article")
  }
}
