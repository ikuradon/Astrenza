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

  /// The date of an article in the forms sites have it. It makes no card by itself.
  @Test func readsWhenAnArticleWasPublished() {
    func published(_ tag: String) -> Int64? { preview("<head><title>T</title>\(tag)</head>")?.published }
    for tag in [
      #"<meta property="article:published_time" content="2026-12-31T09:30:00+09:00">"#,
      #"<meta property="og:article:published_time" content="2026-12-31T00:30:00.000Z">"#,
      #"<meta name="pubdate" content="2026-12-31 00:30">"#,
      #"<meta itemprop="datePublished" content="2026-12-30T19:30:00-0500">"#,
    ] {
      #expect(published(tag) == 1_798_677_000, "\(tag)")
    }
    #expect(published(#"<meta property="article:published_time" content="2026-12-31">"#) == 1_798_718_400)
    #expect(published(#"<meta itemprop="name" content="2026-12-31">"#) == nil)
    #expect(preview(#"<head><meta property="article:published_time" content="2026-12-31"></head>"#) == nil)
  }

  @Test(arguments: [
    "", "yesterday", "2026", "2026-13-01", "2026-02-29", "0001-01-01T00:00:00Z", "99999-01-01", "2026-12-31T25:00:00Z",
    "2026-12-31T00:00:00+99:00", "2026-12-31T00:00:00Zand more", "２０２６-12-31", String(repeating: "2", count: 9_000),
  ]) func whatIsNoDateIsNone(text: String) {
    #expect(PageDate.seconds(text) == nil)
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

  /// The loader's whole 1 MiB of unterminated tags is scanned once, not once per tag (the time limit is a hang cap).
  @Test(.hangCap)
  func aLargePageOfUnterminatedTagsIsScannedOnce() {
    let size = 1 << 20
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

  /// One character holds any number of marks, and a card would lay all of them out: a page's, and what the preview server
  /// or an earlier launch says of one.
  @Test func aTitleOfOneCharacterIsClampedToo() throws {
    let letter = "e" + String(repeating: "\u{301}", count: 500_000)
    #expect(letter.count == 1)
    let html = "<head><title>\(letter)</title><meta name=\"description\" content=\"\(letter)\"></head>"
    for page in [preview(html), LinkPreview(title: letter, description: letter, image: nil)] {
      let page = try #require(page)
      #expect(try #require(page.title).utf8.count < 10_000)
      #expect(try #require(page.description).utf8.count < 10_000)
    }
    let families = String(repeating: "👩‍👩‍👧‍👦", count: 100)
    #expect(preview("<head><title>\(families)</title></head>")?.title == families)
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

  @Test func readsTheDescriptionAndFallsBackToTheMetaDescription() {
    let both = """
      <head><meta name="description" content="plain"><meta property="og:description" content=" An  open\tgraph
      one "></head>
      """
    #expect(preview(both)?.description == "An open graph one")
    #expect(
      preview("<head><meta name=\"description\" content=\"only &amp; this\"></head>")?.description == "only & this")
    #expect(preview("<head><meta name=\"description\" content=\"  \"></head>") == nil)
    let long = String(repeating: "word ", count: 200)
    let description = preview("<head><meta property=\"og:description\" content=\"\(long)\"></head>")?.description
    #expect(description?.count == LinkPreview.maximumDescriptionLength)
  }

  /// A page states its picture's size with tags after the `og:image` they belong to; its other URLs come in between.
  @Test func readsTheImageSizeOfTheImageItShows() {
    let html = """
      <head><meta property="og:image" content="http://cdn.example.com/a.png">
      <meta property="og:image:secure_url" content="https://cdn.example.com/a.png">
      <meta property="og:image:width" content=" 1200 "><meta property="og:image:height" content="630">
      <meta property="og:image" content="https://cdn.example.com/b.png">
      <meta property="og:image:width" content="10"><meta property="og:image:height" content="10"></head>
      """
    #expect(preview(html)?.image == "https://cdn.example.com/a.png")
    #expect(preview(html)?.imageSize == PictureSize(width: 1200, height: 630))
    // The size of an image left out (not HTTPS) is not the size of the next one.
    let skipped = """
      <head><meta property="og:image" content="http://cdn.example.com/a.png">
      <meta property="og:image:width" content="1200"><meta property="og:image:height" content="630">
      <meta property="og:image" content="https://cdn.example.com/b.png"></head>
      """
    #expect(preview(skipped)?.image == "https://cdn.example.com/b.png")
    #expect(preview(skipped)?.imageSize == nil)
  }

  /// A page's numbers are untrusted: zero, negative, huge, fractional or partial sizes are left out, never a trap.
  @Test func anImageSizeThatIsNotTwoSaneSidesIsLeftOut() {
    func size(_ width: String, _ height: String?) -> PictureSize? {
      var html = "<head><meta property=\"og:image\" content=\"https://cdn.example.com/a.png\">"
      html += "<meta property=\"og:image:width\" content=\"\(width)\">"
      if let height { html += "<meta property=\"og:image:height\" content=\"\(height)\">" }
      return preview(html + "</head>")?.imageSize
    }
    #expect(size("1", "100000") == PictureSize(width: 1, height: 100_000))
    for (width, height) in [
      ("0", "10"), ("10", "0"), ("-5", "10"), ("100001", "10"), ("99999999999999999999999", "10"), ("12.5", "10"),
      ("1e3", "10"), ("", "10"), ("0x10", "10"), ("１２", "10"), ("+10", "10"),
    ] {
      #expect(size(width, height) == nil, "\(width) x \(height)")
    }
    #expect(size("10", nil) == nil)
    // Width or height before any image belongs to none.
    let before = """
      <head><meta property="og:image:width" content="10"><meta property="og:image:height" content="10">
      <meta property="og:image" content="https://cdn.example.com/a.png"></head>
      """
    #expect(preview(before)?.imageSize == nil)
    #expect(PictureSize(width: 0, height: 1) == nil && PictureSize(width: 1, height: Int.max) == nil)
    #expect(LinkPreview(title: "t", image: nil, imageSize: PictureSize(width: 1, height: 1)).imageSize == nil)
  }
}
