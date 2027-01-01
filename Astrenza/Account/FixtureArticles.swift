#if DEBUG
  import NostrKit
  import SyncCore

  /// In the fixtures `account-articles` and `account-writer-articles`: articles (NIP-23) that posts quote, answer and
  /// repost, one with everything that can describe one and one with nothing but its text. Newer than every other post.
  /// The first was changed since, which only the relays know (`FixtureSync.bringNewerArticle`).
  extension FixtureTimeline {
    static let articles: [Event] = {
      let writer = event(author: 143, at: start, kind: 0, tags: [], content: #"{"name":"Quay Almanac"}"#)
      let bare = event(author: 144, at: start - 500, kind: 30_023, tags: [["d", "notes"]], content: "Only a text.")
      let quoting = articlePost(3, minutes: 75, "Read this before tonight.\n\(code(for: lamps))")
      let stream = EventCoordinate(kind: 30_311, pubkey: lamps.pubkey, identifier: "tonight")
      return [writer, lamps, bare, quoting] + [
        articlePost(4, minutes: 74, "Short and good.", tags: [["q", "30023:\(bare.pubkey.hex):notes"]]),
        event(
          author: 5, at: articleTime(73), kind: 6,
          tags: [["e", lamps.id.hex], ["a", "30023:\(lamps.pubkey.hex):lamps"], ["k", "30023"]], content: ""),
        articlePost(6, minutes: 72, "Tonight at nine: \(code(for: stream))"),
        articlePost(
          2, minutes: 71, "Lamp twelve has been dark since March.",
          tags: [["e", lamps.id.hex, "", "root"], ["p", lamps.pubkey.hex]]),
        articlePost(7, minutes: 70, "Somebody has to count them.", tags: [["q", quoting.id.hex]]),
        event(
          author: 8, at: articleTime(69), kind: 7,
          tags: [["e", lamps.id.hex], ["a", "30023:\(lamps.pubkey.hex):lamps"], ["p", lamps.pubkey.hex]], content: "🎉"),
      ]
    }()

    static let changedArticle = article(
      at: start - 100, "Counting the lamps of the harbour, second edition",
      "Forty-three lamps stand along the quay now, and each of them has a number painted on its back.")

    private static let lamps = article(
      at: start - 600, "Counting the lamps of the harbour",
      "Forty lamps stand along the quay, and each of them has a number painted on its back. A walk along all of them "
        + "takes one evening, and nobody has ever come back with the same number twice.")

    private static func article(at time: Int64, _ title: String, _ summary: String) -> Event {
      event(
        author: 143, at: time, kind: 30_023,
        tags: [["d", "lamps"], ["title", title], ["summary", summary], ["image", harbourPictures[0]]],
        content: "# \(title)\n\nThis text is **Markdown**, which no screen shows.")
    }

    private static func code(for article: Event) -> String { article.address.map(code) ?? "" }

    private static func code(for address: EventCoordinate) -> String {
      (try? NostrURI.uri(for: .naddr(AddressPointer(coordinate: address)))) ?? ""
    }

    private static func articleTime(_ minutes: Int64) -> Int64 { start + 39 * 600 + minutes * 60 }

    private static func articlePost(_ author: Int, minutes: Int64, _ text: String, tags: [Tag] = []) -> Event {
      event(author: author, at: articleTime(minutes), kind: 1, tags: tags, content: text)
    }
  }

  extension FixtureSync {
    /// The page of an article asks for a newer version of it.
    func bringNewerArticle(for spec: QuerySpec) {
      let changed = FixtureTimeline.changedArticle
      guard spec.kinds == [changed.kind], spec.authors == [changed.pubkey], (try? store.event(id: changed.id)) == nil
      else { return }
      stored([changed])
    }
  }
#endif
