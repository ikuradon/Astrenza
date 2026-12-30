#if DEBUG
  import Foundation
  import HTTPFetch
  import NostrKit

  /// Posts with links, for a made-up preview server that reads them: newer than every other post.
  extension FixtureTimeline {
    static let linked: [Event] = [
      link(author: 2, minutes: 73, "Lights on the water.", "https://news.example.com/harbour"),
      link(author: 3, minutes: 72, "An old page in Japanese.", "https://blog.example.com/sanpo"),
      link(author: 4, minutes: 71, "A site that lets no server in.", "https://closed.example.com/story"),
      link(author: 5, minutes: 70, "A page that names nothing.", "https://files.example.com/list"),
    ]

    /// What the server says of them. It cannot read the one that is not here.
    static let linkedPages = [
      "https://news.example.com/harbour": """
      {"status":"ok","keep":86400,"card":{"url":"https://news.example.com/harbour","title":"The harbour at night",
      "text":"Forty lamps and one ferry: a walk after the last train.","site":"Example News",
      "image":{"url":"https://media.example.com/harbour.jpg","width":1600,"height":1200}}}
      """,
      "https://blog.example.com/sanpo": """
      {"status":"ok","keep":86400,"card":{"url":"https://blog.example.com/sanpo","title":"海辺の散歩道",
      "text":"昔の文字コードで書かれたページも、サーバーが読んでくれます。"}}
      """,
      "https://files.example.com/list": #"{"status":"none","keep":86400}"#,
    ]

    /// Posts whose linked pages this phone reads itself: one never comes, one cannot be read, one names nothing, one says
    /// what it is, and one does so in an old encoding.
    static let lateLinks: [Event] = [
      link(author: 2, minutes: 73, "A page that takes long.", "https://slow.example.com/story"),
      link(author: 3, minutes: 72, "A page that is gone.", "https://gone.example.com/story"),
      link(author: 4, minutes: 71, "A page that names nothing.", "https://empty.example.com/list"),
      link(author: 5, minutes: 70, "Lights on the water.", "https://news.example.com/harbour"),
      link(author: 6, minutes: 69, "A mug from an old shop.", "https://shop.example.com/mug"),
    ]

    /// A linked page as its own site hands it over.
    static func page(at url: URL) async throws(HTTPSLoadError) -> HTTPSResource {
      switch url.host() {
      case "slow.example.com":
        try? await Task.sleep(for: .seconds(3_600))
        throw .timedOut
      case "gone.example.com": throw .timedOut
      case "empty.example.com": return HTTPSResource(body: Data("<p>Nothing</p>".utf8), mediaType: "text/html")
      case "shop.example.com": return HTTPSResource(body: oldShop, mediaType: "text/html", charset: "EUC-JP")
      default: return HTTPSResource(body: site(of: url), mediaType: "text/html")
      }
    }

    private static let oldShop =
      """
      <title>海辺の喫茶店のマグカップ</title>
      <meta name="description" content="昔の文字コードで書かれたページも、そのまま読めます。">
      """.data(using: .japaneseEUC) ?? Data()

    /// What a linked page's own site says. The ones of `latePictures` have a picture.
    static func site(of url: URL) -> Data {
      let picture = """
        <meta property="og:image" content="https://media.example.com/late\(url.path()).jpg">
        <meta property="og:image:width" content="1200"><meta property="og:image:height" content="630">
        """
      return Data(
        """
        <title>A story from its own site</title>
        <meta name="description" content="Read by this phone, from \(url.host() ?? "").">
        \(url.host() == "late.example.com" ? picture : "")
        """.utf8)
    }

    static func link(author: Int, minutes: Int64, _ text: String, _ url: String) -> Event {
      event(
        author: author, at: start + 39 * 600 + minutes * 60, kind: 1, tags: [], content: "\(text)\n\(url)")
    }
  }
#endif
