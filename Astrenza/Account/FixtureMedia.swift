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
    }

    static let waitingPictures: [Event] = {
      let lampPost = media(
        author: 124, minutes: -600, "A lamp, quoted.", [Item(name: "lamp.jpg", dim: "900x1200", blurhash: lamp)])
      return [
        media(author: 2, minutes: 60, "Hills at dusk.", [Item(name: "hills.jpg", dim: "1600x900", blurhash: sky)]),
        media(
          author: 3, minutes: 59, "Five pictures; the second says nothing of itself.",
          [
            Item(name: "sea.jpg", dim: "1600x1200", blurhash: sea), Item(name: "plain.jpg", dim: nil, blurhash: nil),
            Item(name: "leaves.jpg", dim: "900x1200", blurhash: leaves),
            Item(name: "snow.jpg", dim: nil, blurhash: snow),
            Item(name: "lamp.jpg", dim: "900x1200", blurhash: lamp),
          ]),
        media(author: 4, minutes: 58, "A video.", [Item(name: "snow.mp4", dim: "1600x900", blurhash: snow)]),
        event(
          author: 5, at: start + 39 * 600 + 57 * 60, kind: 1, tags: [["q", lampPost.id.hex]],
          content: "A quote of a lamp."),
        lampPost,
        media(
          author: 6, minutes: 56, "Under a cover.", [Item(name: "covered.jpg", dim: "1600x900", blurhash: sky)],
          tags: [["content-warning", "a synthetic one"]]),
      ]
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
