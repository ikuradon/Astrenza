import Testing

@testable import ResolverCore

private let page = "https://example.com/articles/1"

private func preview(_ html: String) -> LinkPreview? {
  OpenGraph.preview(html: Array(html.utf8), pageURL: page)
}

struct OpenGraphTests {
  @Test func readsTheOpenGraphTitleAndImage() {
    let html = """
      <!DOCTYPE html><html><head><title>Page title</title>
      <meta property="og:title" content="An &amp; example &#x2014; title">
      <meta property='og:image' content='https://cdn.example.com/a.png'>
      </head><body><meta property="og:title" content="not this"></body></html>
      """
    #expect(preview(html) == LinkPreview(title: "An & example — title", image: "https://cdn.example.com/a.png"))
  }

  @Test func fallsBackToTheTitleElementAndCollapsesWhitespace() {
    let html = "<html><head><TITLE>\n  A   long\ttitle \n</TITLE></head></html>"
    #expect(preview(html) == LinkPreview(title: "A long title", image: nil))
  }

  @Test func resolvesRootAndSchemeRelativeImagesAndRefusesOthers() {
    func image(_ value: String) -> String? {
      preview("<head><meta property=\"og:image\" content=\"\(value)\"></head>")?.image
    }
    #expect(image("/img/a.png") == "https://example.com/img/a.png")
    #expect(image("//cdn.example.com/a.png") == "https://cdn.example.com/a.png")
    #expect(image("http://example.com/a.png") == nil)
    #expect(image("img/a.png") == nil)
    #expect(image("javascript:alert(1)") == nil)
    #expect(
      OpenGraph.preview(html: Array("<meta property=og:image content=/a.png>".utf8), pageURL: "http://x.test/")
        == nil)
  }

  @Test func skipsCommentsScriptsAndStyles() {
    let html = """
      <head><!-- <meta property="og:title" content="comment"> -->
      <script>var s = '<meta property="og:title" content="script">';</script>
      <style>/* <title>style</title> */</style>
      <meta name="og:title" content=real></head>
      """
    #expect(preview(html)?.title == "real")
  }

  @Test func stopsAtTheBody() {
    #expect(preview("<html><body><meta property=\"og:title\" content=\"late\"></body>") == nil)
  }

  @Test func aPageWithNothingToShowHasNoPreview() {
    #expect(preview("<head><meta property=\"og:title\" content=\"   \"></head>") == nil)
    #expect(preview("") == nil)
    #expect(preview("<head><meta property=\"og:title\" content=\"unterminated") == nil)
  }

  /// An unterminated tag or title runs to the end of the bytes: what follows is its content, never a tag.
  @Test func anUnterminatedTagOrTitleEndsTheScan() {
    #expect(preview("<head><title>no end <meta property=\"og:title\" content=\"inside the title\">") == nil)
    #expect(preview("<head><meta name=\"description\" <meta property=og:title content=late") == nil)
  }

  /// The loader's whole 256 KiB of unterminated tags is scanned once, not once per tag (the time limit is a hang cap).
  @Test(.timeLimit(.minutes(1)))
  func aLargePageOfUnterminatedTagsIsScannedOnce() {
    let size = 256 << 10
    for piece in ["<meta ", "<title>", "<meta content=\"", "<meta a=b "] {
      let html = String(repeating: piece, count: size / piece.utf8.count)
      #expect(preview("<head>" + html) == nil, "\(piece)")
    }
  }

  @Test func clampsALongTitle() {
    let long = String(repeating: "word ", count: 200)
    let title = preview("<head><title>\(long)</title></head>")?.title
    #expect(title?.count == LinkPreview.maximumTitleLength)
  }

  /// A timeline keeps every preview it applied, so a page cannot make it keep an image URL as long as the page.
  @Test func anImageURLPastTheLimitIsLeftOutForTheNextOne() {
    let long = "https://cdn.example.com/" + String(repeating: "a", count: 3_000)
    let longest = "https://cdn.example.com/" + String(repeating: "b", count: LinkPreview.maximumImageURLLength - 24)
    let html = """
      <head><meta property="og:image" content="\(long)"><meta property="og:image" content="\(longest)"></head>
      """
    #expect(longest.utf8.count == LinkPreview.maximumImageURLLength)
    #expect(preview(html)?.image == longest)
    #expect(preview("<head><meta property=\"og:image\" content=\"\(long)\"></head>") == nil)
  }

  @Test func invalidUTF8AndUnknownReferencesDoNotTrap() {
    var bytes = Array("<head><title>bad ".utf8)
    bytes += [0xFF, 0xFE]
    bytes += Array(" &bogus; &#0; &#x110000; &amp</title></head>".utf8)
    let title = OpenGraph.preview(html: bytes, pageURL: page)?.title
    #expect(title == "bad \u{FFFD}\u{FFFD} &bogus; &#0; &#x110000; &amp")
  }
}
