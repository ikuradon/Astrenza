#if DEBUG
  import Foundation
  import NostrCrypto
  import NostrKit
  import SyncCore

  /// How the fixture's launch finds the account's follows (`AccountSync.launch()`).
  enum FixtureLaunch: Sendable {
    /// Discovery first, finishing at once, as without a stored result.
    case discover
    /// A stored result at once; the background discovery never ends.
    case snapshot
    /// No stored result, and a discovery that never ends.
    case noSnapshot
    /// A stored result at once; the background discovery ends later with one more follow.
    case swap
    /// A stored result at once, and `slowSeconds` before Home can begin.
    case slow

    init(mode: String) {
      switch mode {
      case "account-snapshot": self = .snapshot
      case "account-no-snapshot": self = .noSnapshot
      case "account-swap": self = .swap
      case "account-slow": self = .slow
      default: self = .discover
      }
    }
  }

  /// The fixture's home timeline: synthetic notes of the follows, a few of their profiles, a repost and a quote, with ids
  /// and signatures that are plain numbers (never verified, never a real event).
  enum FixtureTimeline {
    static let start: Int64 = 1_700_000_000

    static let stored: [Event] = {
      let notes = (0..<40).map { number in
        note(number, author: 2 + number % 12, at: start + Int64(number) * 600, words: 6 + (number * 7) % 30)
      }
      // Each with a bio longer than the header's four lines, so a pushed profile has a "more" too. All but the last take
      // zaps.
      let bio = (1...6).map { "Line \($0) of a synthetic author's bio, long enough to wrap." }.joined(separator: "\\n")
      let profiles = (2...13).map { author in
        event(
          author: author, at: start, kind: 0, tags: [],
          content: author == 13
            ? #"{"name":"Example Author \#(author)","about":"\#(bio)"}"#
            : #"{"name":"Example Author \#(author)","about":"\#(bio)","lud16":"author\#(author)@example.com"}"#)
      }
      // Below the newest note and its picture note, so the first author name on screen is a followed author's with a
      // profile: the reposted note's author, whose name the repost draws, has none.
      let repost = event(
        author: 9, at: start + 38 * 600 + 150, kind: 6,
        tags: [["e", reposted.id.hex], ["p", reposted.pubkey.hex]], content: "")
      // The author of the quote pinned it, and another post before it.
      let pins = event(
        author: 4, at: start, kind: PinList.kind, tags: [["e", notes[14].id.hex], ["e", quote.id.hex]], content: "")
      return profiles + notes + [repost, reposted, picture, quote, links, long, covered, pins] + conversation + offers
        + account(replyingTo: notes[3])
    }()

    /// The note the fixture's repost draws under its strip: by an author nobody here follows (no row of its own), its
    /// text unlike the notes' so a test reading "Synthetic note N" never finds it. In the middle of a conversation
    /// (`conversation`).
    static let reposted = event(
      author: 123, at: start - 600, kind: 1, tags: answerTags(to: conversationSecond),
      content: "A reposted fixture note, drawn as a full post under the reposter's strip.")

    /// A note with one picture, its size stated, right below the newest note: its box opens the media viewer. The
    /// fixture has no picture cache, so the box shows its placeholder.
    static let picture = event(
      author: 3, at: start + 38 * 600 + 300, kind: 1,
      tags: [["imeta", "url https://media.example.com/fixture.jpg", "dim 1600x900", "alt A synthetic picture"]],
      content: "Synthetic picture https://media.example.com/fixture.jpg")

    /// A note quoting the note the fixture's repost draws: its quote card draws that note, stored, from the first frame.
    static let quote = event(
      author: 4, at: start + 36 * 600 + 300, kind: 1, tags: [["q", reposted.id.hex]],
      content: "A synthetic quote of a fixture note.")

    /// A note whose text has every part a row sets apart: a mention of an author with a stored profile and of one
    /// without, a hashtag, a reference to a note, and a link, which becomes the card. The link's host has no address
    /// in the world, so a test that opens the page asks no server.
    static let links = event(
      author: 6, at: start + 35 * 600 + 300, kind: 1, tags: [["t", "synthetic"], ["t", "テスト"]],
      content: """
        Thanks \(uri(.npub(FixtureData.key(5)))) and \(uri(.npub(FixtureData.key(124)))) for the walk! \
        #synthetic #テスト
        More at https://news.example.com/articles/a-long-path/2026/walks, and before it \(uri(.note(reposted.id))) \
        there was \(uri(.note(picture.id))).
        """)

    /// A note longer than a row shows: it folds with "Read more".
    static let long = event(
      author: 7, at: start + 35 * 600 + 200, kind: 1, tags: [],
      content: (1...14).map { "Paragraph \($0) of a long fixture note, with a few more words so that it wraps." }
        .joined(separator: "\n"))

    /// A note under a content warning, with a link. Its host has no address either.
    static let covered = event(
      author: 8, at: start + 35 * 600 + 100, kind: 1, tags: [["content-warning", "the end of a story"]],
      content: "The fixture note under the content warning. https://news.example.com/end")

    /// What a search on relays finds and the device does not have, in the relay's order.
    static let onlyOnRelays = [
      event(
        author: 126, at: start - 3 * 86_400, kind: 1, tags: [],
        content: "A walk along the synthetic river, found on a relay."),
      event(
        author: 127, at: start - 86_400, kind: 1, tags: [["t", "synthetic"]],
        content: "Another walk a relay found, newer than the one above it. #synthetic"),
    ]

    /// Whose Home another timeline can show: an author the account follows, who follows one it does not. Those posts are
    /// stored once that timeline is opened, among the ones Home shows.
    static let reader = FixtureData.key(5)
    static let readersFollows = [6, 7, 125].map(FixtureData.key)
    static let readersPosts = (0..<20).map { number in
      event(
        author: 125, at: start + Int64(number) * 1200 + 60, kind: 1, tags: [],
        content: "Someone else's note \(number), by a person the fixture account does not follow.")
    }

    /// Posts with the hashtag of `links`, by people the account does not follow: stored once that hashtag's timeline is
    /// opened.
    static let tagged = (0..<20).map { number in
      event(
        author: 126 + number % 2, at: start + Int64(number) * 1200 + 90, kind: 1, tags: [["t", "synthetic"]],
        content: "Tagged note \(number) by somebody, with a few more words so that it wraps. #synthetic")
    }

    /// The post of the account that writes, right below the newest note.
    static let written: [Event] = {
      let draft = EventDraft(
        kind: 1, content: "A synthetic post of the account's own.", tags: [], createdAt: start + 38 * 600 + 450)
      return [try? FixtureData.writerKey.sign(draft)].compactMap(\.self)
    }()

    /// The mute list of the account that writes, by another app: nothing in it is in the fixture's posts. The private part
    /// is `[["word","surprise"],["t","finale"]]`, encrypted by the account's key to itself (NIP-44).
    static let muteList: [Event] = {
      let content =
        "AgcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHITtjyn55tO6dnpU+BGnHpqKFfIyJKVFeF3v+G+dQiA52l5iHp4A6Ooog06lK+6pG"
        + "uHZiwKF6/r7Xbb4GjZmp2gAajLLmyQhjM5VLupvYGgFSr7mLofgC1adkwvIUYNAtZ4w="
      let draft = EventDraft(
        kind: 10_000, content: content,
        tags: [["p", FixtureData.key(130).hex], ["word", "spoiler"], ["t", "spoilers"]], createdAt: start)
      return [try? FixtureData.writerKey.sign(draft)].compactMap(\.self)
    }()

    private static func uri(_ entity: NIP19Entity) -> String { (try? NostrURI.uri(for: entity)) ?? "" }

    /// The account's own profile (a bio longer than the header's four lines), its contact list and its posts: more
    /// than a profile page, every tenth one a reply ("With replies" only). All are older than what Home reaches, which
    /// shows the account's own posts too: its newest stays the follows' last note.
    static func account(replyingTo target: Event) -> [Event] {
      let author = 1
      let bio = (1...8).map { "Line \($0) of a synthetic bio that is long enough to wrap." }.joined(separator: "\\n")
      let profile = event(
        author: author, at: start, kind: 0, tags: [],
        content: #"{"name":"Example Reader","about":"\#(bio)","lud16":"reader@example.com"}"#)
      let contacts = event(
        author: author, at: start, kind: 3, tags: FixtureData.follows.map { ["p", $0.hex] }, content: "")
      let posts = (0..<accountPosts).map { number in
        let time = start - 10 * 86_400 + Int64(number) * 300
        guard number % 10 == 9 else { return note(3_000 + number, author: author, at: time, words: 5 + number % 20) }
        return event(
          author: author, at: time, kind: 1, tags: [["e", target.id.hex, "", "reply"], ["p", target.pubkey.hex]],
          content: "Synthetic reply \(number)")
      }
      return [profile, contacts] + posts
    }

    /// The account's posts: more than a query's page (`QueryPlanner.pageLimit`).
    static let accountPosts = 60

    /// The follow the `account-swap` fixture's background discovery adds, and its posts: newer than every stored post,
    /// older than every refreshed one.
    static let swapAuthor = FixtureData.key(122)
    static let swapped: [Event] = (0..<3).map { offset in
      note(2_000 + offset, author: 122, at: start + 50_000 + Int64(offset) * 60, words: 10 + offset * 8)
    }
    /// How long after the home sync started the `account-swap` fixture's background discovery ends: time for a UI test
    /// to scroll and note the post it reads.
    static let swapSeconds = 15.0
    /// How long the `account-slow` fixture takes before Home can begin.
    static let slowSeconds = 8.0

    /// How long a refresh takes before it stores its posts.
    static let refreshLength = Duration.seconds(5)

    /// A refresh that ends with nothing stored, its posts coming from the live stream `delay` after its end.
    struct LateRefresh {
      /// How long it takes.
      var length: Duration
      /// What it stores `earlyRefreshDelay` after its first run started, before it waits.
      var early: [Event] = []
      var delay = lateRefreshDelay
    }

    /// The fixtures whose refresh ends with nothing stored: five seconds, or about 0.3 s for `account-bounce-refresh`,
    /// which then ends while the list still bounces back after the pull's lift (from the lift to about 0.65 s after
    /// it), as a fast relay's newest page does; `account-early-refresh` stores two posts first. The posts of `account-live`
    /// come once the list rests at its top again, those of `account-nothing-new` not while a test runs.
    static let lateRefreshes: [String: LateRefresh] = [
      "account-late-refresh": LateRefresh(length: refreshLength),
      "account-bounce-refresh": LateRefresh(length: .milliseconds(300)),
      "account-early-refresh": LateRefresh(length: refreshLength, early: earlyRefreshed),
      "account-live": LateRefresh(length: .milliseconds(300), delay: .seconds(3)),
      "account-nothing-new": LateRefresh(length: .milliseconds(300), delay: .seconds(3_600)),
    ]

    /// How long after its start the `account-early-refresh` fixture's refresh stores `earlyRefreshed`: while the pull's
    /// finger still holds the list (a UI test holds it 1.5 s).
    static let earlyRefreshDelay = Duration.milliseconds(450)

    /// The two posts the `account-early-refresh` fixture's refresh stores first: newer than every stored post, older
    /// than every refreshed one. Their lengths are what leaves the list, on the default simulator, resting after the
    /// lift with part of the refresh control's band shown (with two posts of 35 words it rests clear of the band).
    static let earlyRefreshed = [
      note(504, author: 2, at: start + 65_000, words: 35), note(505, author: 2, at: start + 65_060, words: 30),
    ]

    /// How long after its end a late refresh (`lateRefreshes`) stores its posts: inside the time UIKit takes to close
    /// the refresh control's band at the list's top (about 0.3 s), and inside the bounce after the pull's lift for
    /// `account-bounce-refresh`.
    static let lateRefreshDelay = Duration.milliseconds(100)

    /// The posts the `round`th refresh stores: newer than every stored one, and each long enough that its row is more
    /// than twice the refresh control's band (so the band, showing the end of one, never shows more than half of it).
    static func refreshed(_ round: Int) -> [Event] {
      (0..<2).map { offset in
        let number = 1_000 + round * 2 + offset
        return note(number, author: 2 + offset, at: start + 100_000 + Int64(number) * 60, words: 40 + offset * 10)
      }
    }

    /// The posts the relays hold in the two days before the stored ones, ten minutes apart.
    static func older(in slice: ClosedRange<Int64>) -> [Event] {
      (1...288).map { ($0, start - Int64($0) * 600) }.filter { slice.contains($0.1) }.map { number, time in
        note(5_000 + number, author: 2 + number % 12, at: time, words: 6 + (number * 7) % 30)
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
