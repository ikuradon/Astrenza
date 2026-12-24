#if DEBUG
  import NostrKit

  /// Posts by people nobody here follows, so none of them is in Home: two of them look like spam in the list of their
  /// hashtag and in a search (docs/spec.md, "Search and hashtags"). One of them posts often, under another hashtag.
  extension FixtureTimeline {
    static let offers: [Event] = {
      let offer = "Synthetic lamps at half the price, only today, for everybody who asks in time."
      let texts = [
        "A synthetic lamp I built myself, with a few words about how. #offers",
        "\(offer) #offers",
        "\(offer.uppercased())\nhttps://www.example.com/lamps #offers",
        "Lamps, lamps and lamps! #offers #lamps #light #home #garden #today #cheap #kitchen #table #floor #desk #bulbs",
        "Where do you all buy lamps? #offers",
      ]
      let posts = texts.enumerated().map { number, text in
        event(
          author: 126 + number, at: start + 6_000 - Int64(number) * 600, kind: 1, tags: [["t", "offers"]], content: text
        )
      }
      let often = (1...7).map { number in
        event(
          author: number == 3 ? 136 : 135, at: start + 6_000 - Int64(number) * 600, kind: 1, tags: [["t", "stall"]],
          content: "Synthetic stall news, part \(number). #stall")
      }
      return posts + often
    }()
  }
#endif
