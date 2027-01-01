#if DEBUG
  import Foundation
  import HTTPFetch
  import NostrKit

  /// The pages of the fixtures' links.
  extension FixtureTimeline {
    /// A linked page as its own site hands it over: one names nothing, one says what it is in an old encoding.
    static func page(at url: URL) -> HTTPSResource {
      switch url.host() {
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
