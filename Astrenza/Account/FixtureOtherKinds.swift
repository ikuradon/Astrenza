#if DEBUG
  import NostrKit

  /// In the fixture `account-kinds`: posts that quote, answer and repost what is no note. A picture post, another under a
  /// warning, a comment on the first, and a poll, by people the account does not follow. Newer than every other post.
  extension FixtureTimeline {
    static let otherKinds: [Event] = {
      let guests = [(141, "Harbour Lamps"), (142, "Late Ferry")].map { author, name in
        event(author: author, at: start, kind: 0, tags: [], content: #"{"name":"\#(name)"}"#)
      }
      let harbour = event(
        author: 141, at: start - 700, kind: 20,
        tags: [["title", "The harbour at night"], ["t", "synthetic"]]
          + zip(harbourPictures, ["1600x1200", "900x1200", "1600x1200"]).map {
            ["imeta", "url \($0)", "m image/jpeg", "dim \($1)", "alt Synthetic hills by the water"]
          },
        content: "Forty lamps and one ferry, after the last train. #synthetic")
      let covered = event(
        author: 141, at: start - 690, kind: 20,
        tags: [["title", "The end"], ["content-warning", "heights"], ["imeta", "url \(harbourPictures[0])"]],
        content: "From the top of the crane.")
      let remark = comment(142, at: start - 650, on: harbour, "Which quay is that? The third lamp looks new.")
      let poll = event(
        author: 142, at: start - 640, kind: 1068, tags: [["option", "a", "Yes"], ["option", "b", "No"]],
        content: "Is the ferry late again?")
      let answer = post(
        5, minutes: 71, "The third one from the left is my favourite.", tags: [["e", remark.id.hex, "", "reply"]])
      return guests + [harbour, covered, remark, poll, answer] + [
        post(6, minutes: 70, "Who still remembers this one?", tags: [["q", poll.id.hex]]),
        event(author: 8, at: time(69), kind: 6, tags: [["e", poll.id.hex], ["k", "1068"]], content: ""),
        post(7, minutes: 72, "Not for everybody.", tags: [["q", covered.id.hex]]),
        post(4, minutes: 73, "A good question under it.", tags: [["q", remark.id.hex]]),
        // Named without a mark, as some clients do.
        post(2, minutes: 74, "I was on that ferry!", tags: [["e", harbour.id.hex], ["p", harbour.pubkey.hex]]),
        post(3, minutes: 75, "Look at these pictures.", tags: [["q", harbour.id.hex]]),
      ]
    }()

    static let harbourPictures = (1...3).map { "https://media.example.com/harbour-\($0).jpg" }

    @MainActor static func keepHarbourPictures() {
      for (number, url) in harbourPictures.enumerated() { FixturePictures.keepPicture(number + 1, for: url) }
    }

    private static func time(_ minutes: Int64) -> Int64 { start + 39 * 600 + minutes * 60 }

    private static func post(_ author: Int, minutes: Int64, _ text: String, tags: [Tag]) -> Event {
      event(author: author, at: time(minutes), kind: 1, tags: tags, content: text)
    }

    private static func comment(_ author: Int, at time: Int64, on post: Event, _ text: String) -> Event {
      let (id, kind, person) = (post.id.hex, "\(post.kind)", post.pubkey.hex)
      return event(
        author: author, at: time, kind: 1111,
        tags: [
          ["E", id, "", person], ["K", kind], ["P", person], ["e", id, "", person], ["k", kind], ["p", person],
        ],
        content: text)
    }
  }
#endif
