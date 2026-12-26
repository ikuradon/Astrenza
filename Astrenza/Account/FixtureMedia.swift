#if DEBUG
  import NostrKit

  /// Pictures that never load, of the fixtures `account-pictures` and `account-pictures-mobile`: newer than every other
  /// post. Their blurhashes were made from drawn scenes (hills, the sea, leaves, a lamp, snow), no photos.
  extension FixtureTimeline {
    private static let sky = "LkHm.r$iWWNbXqNbj@so1PWVj@jt"
    private static let sea = "LsCIq1eqfjf7?df%fQfjozfjfQfQ"
    private static let leaves = "TZH-YY2HsVgvfQfQf%fQfQf%fQfQ"
    private static let lamp = "TGCP9E0h0i~9ENIq0i%0%059$~$~"
    private static let snow = "LOPjidfQfQfQ0MfQfQfQIWfQfQfQ"

    private struct Item {
      let name: String
      let dim: String?
      let blurhash: String?

      init(_ name: String, dim: String? = nil, blurhash: String? = nil) {
        (self.name, self.dim, self.blurhash) = (name, dim, blurhash)
      }
    }

    static let waitingPictures: [Event] = {
      let lampPost = media(
        author: 124, minutes: -600, "A lamp, quoted.", [Item("lamp.jpg", dim: "900x1200", blurhash: lamp)])
      return [
        media(author: 2, minutes: 60, "Hills at dusk.", [Item("hills.jpg", dim: "1600x900", blurhash: sky)]),
        media(
          author: 3, minutes: 59, "Five pictures; the second says nothing of itself.",
          [
            Item("sea.jpg", dim: "1600x1200", blurhash: sea), Item("plain.jpg"),
            Item("leaves.jpg", dim: "900x1200", blurhash: leaves),
            Item("snow.jpg", blurhash: snow),
            Item("lamp.jpg", dim: "900x1200", blurhash: lamp),
          ]),
        media(author: 4, minutes: 58, "A video.", [Item("snow.mp4", dim: "1600x900", blurhash: snow)]),
        event(
          author: 5, at: start + 39 * 600 + 57 * 60, kind: 1, tags: [["q", lampPost.id.hex]],
          content: "A quote of a lamp."),
        lampPost,
        media(
          author: 6, minutes: 56, "Under a cover.", [Item("covered.jpg", dim: "1600x900", blurhash: sky)],
          tags: [["content-warning", "a synthetic one"]]),
      ]
    }()

    /// Posts that say nothing of their pictures, and a link whose card has one.
    static let unsaidPictures: [Event] = [
      media(author: 2, minutes: 73, "Hills at dusk.", [Item("hills.jpg")]),
      media(author: 3, minutes: 72, "The sea, and leaves.", [Item("sea.jpg"), Item("leaves.jpg")]),
      media(author: 4, minutes: 71, "A link.\nhttps://news.example.com/harbour", []),
      media(author: 5, minutes: 70, "A lamp.", [Item("lamp.jpg")]),
    ]

    /// Posts whose pictures take a moment each, in turn: one, three, a link, two, one nothing is said of, and four.
    static let latePictures: [Event] = (0..<42).map { number in
      func item(_ index: Int, dim: String? = "1600x1200", _ blurhash: String? = nil) -> Item {
        Item("late-\(number)-\(index).jpg", dim: dim, blurhash: blurhash)
      }
      let (author, minutes, text) = (2 + number % 12, Int64(200 - number), "Late pictures, \(number).")
      let items: [Item]
      switch number % 6 {
      case 0: items = [item(1, sky)]
      case 1: items = [item(1, dim: "900x1200", leaves), item(2, sea), item(3, lamp)]
      case 2: return link(author: author, minutes: minutes, text, "https://late.example.com/\(number)")
      case 3: items = [item(1, dim: "900x1200"), item(2, dim: "900x1200")]
      case 4: items = [item(1, dim: nil)]
      default: items = [item(1, sea), item(2), item(3, snow), item(4)]
      }
      return media(author: author, minutes: minutes, text, items)
    }

    /// What a made-up preview server knows of them.
    static let pictureFacts = {
      let facts = [
        ("hills", 1_600, 900, sky), ("sea", 1_600, 1_200, sea), ("leaves", 900, 1_200, leaves),
        ("harbour", 1_600, 1_200, sea), ("lamp", 900, 1_200, lamp),
      ].map { name, width, height, blurhash in
        #""https://media.example.com/\#(name).jpg":{"width":\#(width),"height":\#(height),"blurhash":"\#(blurhash)"}"#
      }
      return #"{"pictures":{\#(facts.joined(separator: ","))}}"#
    }()

    private static func media(
      author: Int, minutes: Int64, _ text: String, _ media: [Item],
      tags: [Tag] = []
    ) -> Event {
      let urls = media.map { "https://media.example.com/\($0.name)" }
      let entries = zip(media, urls).map { item, url in
        Tag(
          ["imeta", "url \(url)"]
            + [item.dim.map { "dim \($0)" }, item.blurhash.map { "blurhash \($0)" }].compactMap(\.self))
      }
      return event(
        author: author, at: start + 39 * 600 + minutes * 60, kind: 1, tags: entries + tags,
        content: ([text] + urls).joined(separator: "\n"))
    }
  }
#endif
