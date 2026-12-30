#if DEBUG
  import NostrKit

  /// What a stranger may sign, and an app must bear, in the fixture `account-strange`: the first and the last second there
  /// is, sizes no picture has, texts without an end. All by one author the account follows, so Home, a profile, Mentions
  /// and a search have them.
  extension FixtureTimeline {
    private static let stranger = 14

    static func strange(for account: PublicKey) -> [Event] {
      let marks = "e" + String(repeating: "\u{301}", count: 100_000)
      let endless = String(repeating: "strange", count: 40_000)
      let pictures = (0..<400).map { "https://media.example.com/strange-\($0).jpg" }
      let sizes = [
        "dim 99999999999999999999x1", "dim 100000x1", "dim 1x100000", "dim -5x-5", "dim 0x0",
        "size 9223372036854775807",
      ]
      let last = post(.max, "dated at the last second there is.")
      let first = post(.min, "dated at the first second there is.")
      let own = (stored + written).last { $0.pubkey == account && $0.kind == 1 && $0.tags.isEmpty }
      return [
        event(
          author: stranger, at: .max, kind: 0, tags: [],
          content: #"{"name":"Strange \#(marks)","about":"\#(endless)","lud16":"\#(endless)@example.com"}"#),
        last, first, post(0, "dated at the second everything counts from."), post(-1, "dated a second before that."),
        // The first second of the year 10000.
        post(253_402_300_800, "dated after every calendar."),
        post(.max - 1, "one letter with \(marks) many marks."),
        post(.max - 2, "one word without an end: \(endless)"),
        post(.max - 3, "a line\(String(repeating: "\n", count: 20_000))for every second."),
        post(
          .max - 4, "of many pictures. \(pictures.joined(separator: " "))",
          tags: pictures.enumerated().map { ["imeta", "url \($1)", sizes[$0 % sizes.count]] }),
        post(.max - 5, "quoting the first.", tags: [["q", first.id.hex], ["expiration", "99999999999999999999"]]),
        event(author: stranger, at: .max - 6, kind: 6, tags: [["e", last.id.hex]], content: ""),
        event(author: stranger, at: .min + 1, kind: 6, tags: [["e", first.id.hex]], content: ""),
        // What Mentions shows of it: a reply, and a reaction from each end of time.
        post(
          .max - 7, "answering \(marks)",
          tags: [["p", account.hex]] + (own.map { [["e", $0.id.hex, "", "root"]] } ?? [])),
      ]
        + (own.map { own in
          [Int64.max, .min].map { time in
            event(
              author: stranger, at: time, kind: 7, tags: [["e", own.id.hex], ["p", account.hex]], content: marks)
          } + greatestZaps(of: account, for: own)
        } ?? [])
    }

    private static func post(_ time: Int64, _ text: String, tags: [Tag] = []) -> Event {
      event(author: stranger, at: time, kind: 1, tags: tags, content: "A strange post, \(text)")
    }
  }
#endif
