#if DEBUG
  import NostrKit
  import StoreCore
  import TimelineSources

  /// What others wrote to the fixture's accounts: people nobody here follows, so none of it is in Home. The times are
  /// near now, unlike the timeline's: Mentions shows what came in the last days before it asks for older entries.
  extension FixtureTimeline {
    static func mentions(of account: PublicKey, now: Int64) -> [Event] {
      let posts = (stored + written).filter { $0.pubkey == account && $0.kind == 1 && $0.tags.isEmpty }
      guard let post = posts.last else { return [] }
      let pictured = account == photographed.pubkey ? photographed : post
      let hello = (try? NostrURI.uri(for: .npub(account))) ?? ""
      let profiles = (131...135).map { author in
        event(author: author, at: start, kind: 0, tags: [], content: #"{"name":"Example Person \#(author)"}"#)
      }
      // Reactions of three people that stand together, and others alone.
      return profiles + [
        reaction(to: post, by: 131, at: now - 300, "+"),
        event(
          author: 132, at: now - 3_600, kind: 1, tags: [["e", post.id.hex, "", "root"], ["p", account.hex]],
          content: "A synthetic reply to the account."),
        reaction(to: pictured, by: 133, at: now - 7_200, "🎉"),
        reaction(to: pictured, by: 134, at: now - 7_400, cat),
        reaction(to: pictured, by: 135, at: now - 7_500, "🎉"),
        event(author: 134, at: now - 90_000, kind: 6, tags: about(post), content: ""),
        event(
          author: 131, at: now - 100_000, kind: 1, tags: [["p", account.hex]],
          content: "A synthetic mention of \(hello)."),
      ] + receivedZaps(of: account, for: post, now: now) + (pictured == post ? [] : [pictured])
    }

    /// Mentions were read a day ago: five entries came since.
    static func mentionMarks(now: Int64) -> MentionMarks { MentionMarks(seen: .above(second: now - 86_400)) }

    /// More people than a row has room for, with more emoji than fit, right below the others of the last day: only in the
    /// modes that end in `-reactions`.
    static func crowd(of account: PublicKey, now: Int64) -> [Event] {
      guard let post = (stored + written).last(where: { $0.pubkey == account && $0.kind == 1 && $0.tags.isEmpty })
      else { return [] }
      let used = ["+", "🎉", "👀", "🔥", "🚀", "😂", "🙏", "🌊"]
      return used.indices.map { reaction(to: post, by: 150 + $0, at: now - 80_000 - Int64($0), used[$0]) }
        + (0..<120).map { reaction(to: post, by: 160 + $0, at: now - 81_000 - Int64($0), "+") }
    }

    /// The account's post with a picture: one of its oldest, so no list begins with it. The picture is there in the modes
    /// that end in `-reactions`.
    static let photographed = event(
      author: 1, at: start - 10 * 86_400 + 150, kind: 1,
      tags: [["imeta", "url \(photograph)", "dim 1600x1200", "alt Synthetic hills"]],
      content: "The synthetic hills behind the house, on the first clear morning. \(photograph)")
    static let photograph = "https://media.example.com/hills-of-mine.jpg"

    private static func about(_ post: Event) -> [Tag] { [["e", post.id.hex], ["p", post.pubkey.hex]] }

    private static func reaction(to post: Event, by author: Int, at time: Int64, _ emoji: String) -> Event {
      event(author: author, at: time, kind: 7, tags: about(post), content: emoji)
    }

    private static func reaction(to post: Event, by author: Int, at time: Int64, _ emoji: CustomEmoji?) -> Event {
      event(
        author: author, at: time, kind: 7, tags: about(post) + [emoji?.tag].compactMap(\.self),
        content: emoji.map { ":\($0.shortcode):" } ?? "+")
    }
  }
#endif
