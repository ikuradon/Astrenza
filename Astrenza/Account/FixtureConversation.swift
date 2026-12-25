#if DEBUG
  import NostrKit

  /// The conversation around the note the fixture's repost and quote draw (`FixtureTimeline.reposted`), for the post
  /// detail: two parents above it, replies below it nested deeper than they are indented, one of them with a long text,
  /// a second answer to one of them, and one reply to a note no relay has. By authors nobody here follows, so Home shows
  /// no row of it.
  extension FixtureTimeline {
    static let conversationStart = event(
      author: 124, at: start - 3_600, kind: 1, tags: [],
      content: "A synthetic question that starts a conversation: what does a fixture note say?")

    static let conversationSecond = answer(
      125, at: start - 1_800, to: conversationStart, "A first synthetic answer, with a question back.")

    /// The tags of a reply to `parent` in this conversation (NIP-10, marked).
    static func answerTags(to parent: Event) -> [Tag] {
      let root: Tag = ["e", conversationStart.id.hex, "", "root"]
      return parent.id == conversationStart.id ? [root] : [root, ["e", parent.id.hex, "", "reply"]]
    }

    private static func answer(_ author: Int, at time: Int64, to parent: Event, _ content: String) -> Event {
      event(author: author, at: time, kind: 1, tags: answerTags(to: parent), content: content)
    }

    static let conversation: [Event] = {
      let long = answer(
        125, at: start - 500, to: reposted,
        "A long synthetic reply. "
          + (1...24).map { "Sentence \($0) goes on so that the text folds." }.joined(separator: " "))
      let nested = answer(124, at: start - 400, to: long, "A synthetic reply to the long one.")
      let deeper = answer(126, at: start - 300, to: nested, "A synthetic reply to that reply.")
      var exchange = [deeper]
      for index in 1...4 {
        exchange.append(
          answer(
            124 + index % 2, at: start - 300 + Int64(index), to: exchange[index - 1], "Exchange \(index), one below."))
      }
      let second = answer(127, at: start - 250, to: nested, "A second synthetic answer, far below what it answers.")
      let last = answer(127, at: start - 200, to: reposted, "A second synthetic reply to the fixture note.")
      let missing = event(author: 128, at: start - 150, kind: 1, tags: [], content: "Not stored.")
      // It names the fixture note between the two, as some clients do: only so its place is known.
      let orphan = event(
        author: 126, at: start - 100, kind: 1, tags: [["e", reposted.id.hex]] + answerTags(to: missing),
        content: "A synthetic reply to a note no relay has.")
      let profiles = (124...127).map { author in
        event(
          author: author, at: start, kind: 0, tags: [],
          content: #"{"name":"Example Guest \#(author)","nip05":"guest\#(author)@example.com"}"#)
      }
      return profiles + [conversationStart, conversationSecond, long, nested] + exchange + [second, last, orphan]
    }()
  }
#endif
