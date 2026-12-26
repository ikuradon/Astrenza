#if DEBUG
  import Foundation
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
