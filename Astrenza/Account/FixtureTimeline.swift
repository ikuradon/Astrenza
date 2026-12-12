#if DEBUG
  import NostrKit
  import SyncCore

  /// The fixture's home timeline: synthetic notes of the follows, a few of their profiles and a repost, with ids and
  /// signatures that are plain numbers (never verified, never a real event).
  enum FixtureTimeline {
    static let start: Int64 = 1_700_000_000

    static let stored: [Event] = {
      let notes = (0..<40).map { number in
        note(number, author: 2 + number % 12, at: start + Int64(number) * 600, words: 6 + (number * 7) % 30)
      }
      // Each with a bio longer than the header's four lines, so a pushed profile has a "more" too.
      let bio = (1...6).map { "Line \($0) of a synthetic author's bio, long enough to wrap." }.joined(separator: "\\n")
      let profiles = (2...13).map { author in
        event(
          author: author, at: start, kind: 0, tags: [],
          content: #"{"name":"Example Author \#(author)","about":"\#(bio)"}"#)
      }
      let target = notes[3]
      let repost = event(
        author: 9, at: start + 40 * 600, kind: 6,
        tags: [["e", target.id.hex], ["p", target.pubkey.hex]], content: "")
      return profiles + notes + [repost] + account(replyingTo: target)
    }()

    /// The account's own profile (a bio longer than the header's four lines), its contact list and its posts: more
    /// than a profile page, every tenth one a reply ("With replies" only).
    static func account(replyingTo target: Event) -> [Event] {
      let author = 1
      let bio = (1...8).map { "Line \($0) of a synthetic bio that is long enough to wrap." }.joined(separator: "\\n")
      let profile = event(
        author: author, at: start, kind: 0, tags: [], content: #"{"name":"Example Reader","about":"\#(bio)"}"#)
      let contacts = event(
        author: author, at: start, kind: 3, tags: FixtureData.follows.map { ["p", $0.hex] }, content: "")
      let posts = (0..<accountPosts).map { number in
        let time = start + 30_000 + Int64(number) * 300
        guard number % 10 == 9 else { return note(2_000 + number, author: author, at: time, words: 5 + number % 20) }
        return event(
          author: author, at: time, kind: 1, tags: [["e", target.id.hex, "", "reply"], ["p", target.pubkey.hex]],
          content: "Synthetic reply \(number)")
      }
      return [profile, contacts] + posts
    }

    /// The account's posts: more than one profile page (`AuthorPages.pageLimit`).
    static let accountPosts = 60

    /// How long a refresh takes before it stores its posts.
    static let refreshSeconds = 5.0

    /// The posts the `round`th refresh stores: newer than every stored one.
    static func refreshed(_ round: Int) -> [Event] {
      (0..<2).map { offset in
        let number = 1_000 + round * 2 + offset
        return note(number, author: 2 + offset, at: start + 100_000 + Int64(number) * 60, words: 8 + offset * 10)
      }
    }

    static func note(_ number: Int, author: Int, at time: Int64, words: Int) -> Event {
      let text = (0..<words).map { "word\($0 + 1)" }.joined(separator: " ")
      return event(author: author, at: time, kind: 1, tags: [], content: "Synthetic note \(number): \(text)")
    }

    /// An event whose id is its kind, author and time written out as a number (unique in the fixture).
    static func event(author: Int, at time: Int64, kind: Int, tags: [Tag], content: String) -> Event {
      let id = String(format: "%016llx%016llx%032llx", Int64(kind), Int64(author), time)
      return Event(
        id: FixtureData.fixed(EventID(hex: id)), pubkey: FixtureData.key(author),
        createdAt: time, kind: kind, tags: tags, content: content,
        sig: FixtureData.fixed(Signature(hex: String(repeating: "c", count: 128))))
    }
  }
#endif
