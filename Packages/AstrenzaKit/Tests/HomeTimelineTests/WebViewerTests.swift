import Foundation
import Testing

@testable import HomeTimeline

/// The sites that show a post on the web (docs/spec.md, "Links"). The codes are made up and name nothing.
struct WebViewerTests {
  private let post = "nevent1made0up0post"
  private let article = "naddr1made0up0article"

  @Test(arguments: [
    (WebViewer.njump, "https://njump.me/", "https://njump.me/"),
    (.nostter, "https://nostter.app/", "https://nostter.app/"),
    (.jumble, "https://jumble.social/", "https://jumble.social/"),
    (.primal, "https://primal.net/e/", "https://primal.net/a/"),
  ])
  func eachSiteHasItsPageOfAPostAndOfAnArticle(_ viewer: WebViewer, _ posts: String, _ articles: String) {
    let pages = WebPages(viewer: viewer)
    // As the app hands it over, and in upper case, as a QR code may have it.
    #expect(pages.page(of: "nostr:\(post)")?.absoluteString == posts + post)
    #expect(pages.page(of: article.uppercased())?.absoluteString == articles + article)
  }

  @Test(arguments: [
    ("https://example.com/", "https://example.com/CODE"),
    ("https://example.com", "https://example.com/CODE"),
    ("https://example.com/notes", "https://example.com/notes/CODE"),
    ("https://example.com/?id=", "https://example.com/?id=CODE"),
    ("https://example.com/#", "https://example.com/#CODE"),
    ("https://example.com/%s/view", "https://example.com/CODE/view"),
    ("https://example.com/e/note1another0post?tab=all", "https://example.com/e/CODE?tab=all"),
    ("https://example.com/p/npub1some0body", "https://example.com/p/CODE"),
    ("HTTPS://Example.com:8443/a", "HTTPS://Example.com:8443/a/CODE"),
    ("example.com", "https://example.com/CODE"),
    ("  example.com/\n", "https://example.com/CODE"),
  ])
  func anAddressOfOnesOwnTakesTheCode(_ typed: String, _ page: String) {
    for code in [post, article] {
      let page = page.replacing("CODE", with: code)
      #expect(WebPages(viewer: .own, address: typed).page(of: "nostr:\(code)")?.absoluteString == page)
    }
  }

  /// Nothing that is no site of its own opens, and never one the code would name: njump.me does until it is valid.
  @Test(arguments: [
    "", " ", "example", "example.", "http://example.com/", "nostr://example.com/", "https://somebody@example.com/",
    "https://somebody:secret@example.com/", "example.com@example.org", "https://%s.example.com/",
    "https://example.com%s",
    "https://example.com:%s/", "https://npub1some0body.example.com/", "https://exam ple.com/", "javascript:alert(1)//.",
  ])
  func whatIsNoAddressOfASiteOpensNjump(_ typed: String) {
    #expect(WebPages.own(typed, of: post) == nil)
    #expect(WebPages(viewer: .own, address: typed).page(of: post)?.absoluteString == "https://njump.me/\(post)")
  }
}
