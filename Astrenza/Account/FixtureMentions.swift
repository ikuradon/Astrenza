#if DEBUG
  import NostrKit
  import StoreCore

  /// What others wrote to the fixture's accounts: people nobody here follows, so none of it is in Home. The times are
  /// near now, unlike the timeline's: Mentions shows what came in the last days before it asks for older entries.
  extension FixtureTimeline {
    static func mentions(of account: PublicKey, now: Int64) -> [Event] {
      let posts = (stored + written).filter { $0.pubkey == account && $0.kind == 1 && $0.tags.isEmpty }
      guard let post = posts.last else { return [] }
      let about: [Tag] = [["e", post.id.hex], ["p", account.hex]]
      let hello = (try? NostrURI.uri(for: .npub(account))) ?? ""
      let profiles = (131...134).map { author in
        event(author: author, at: start, kind: 0, tags: [], content: #"{"name":"Example Person \#(author)"}"#)
      }
      return profiles + [
        event(author: 131, at: now - 300, kind: 7, tags: about, content: "+"),
        event(
          author: 132, at: now - 3_600, kind: 1, tags: [["e", post.id.hex, "", "root"], ["p", account.hex]],
          content: "A synthetic reply to the account."),
        event(author: 133, at: now - 7_200, kind: 7, tags: about, content: "🎉"),
        event(author: 134, at: now - 90_000, kind: 6, tags: about, content: ""),
        event(
          author: 131, at: now - 100_000, kind: 1, tags: [["p", account.hex]],
          content: "A synthetic mention of \(hello)."),
      ] + receivedZaps(of: account, for: post, now: now)
    }

    /// Mentions were read a day ago: three entries came since.
    static func mentionMarks(now: Int64) -> MentionMarks { MentionMarks(seen: .above(second: now - 86_400)) }
  }
#endif
