import NostrKit
import RelayCore

/// Where somebody writes beside the relays they are read from, as the daily look found out (`DailyLook`): one relay for
/// each person, kept with the account. The proof is a post that the relay sent, that was new to the store, and that none
/// of the relays they are read from is known to have an hour after its date. `event_seen` alone would be none: it notes
/// copies nobody checked too.
public struct LearnedRelays: Hashable, Sendable {
  /// Dropped after that time unless a look finds something there again, in seconds.
  public static let stay: Int64 = 30 * 86_400
  /// A younger post may still be on its way to the other relays.
  static let patience: Int64 = 3600

  public struct Entry: Hashable, Sendable {
    public let relay: RelayURL
    /// When a post was last found there and nowhere else, in Unix seconds.
    public let found: Int64

    public init(relay: RelayURL, found: Int64) { (self.relay, self.found) = (relay, found) }
  }

  /// A post a look brought that was new to the store.
  public struct Find: Hashable, Sendable {
    public let id: EventID
    public let author: PublicKey
    public let createdAt: Int64
    public let relay: RelayURL

    public init(id: EventID, author: PublicKey, createdAt: Int64, relay: RelayURL) {
      (self.id, self.author, self.createdAt, self.relay) = (id, author, createdAt, relay)
    }
  }

  public private(set) var entries: [PublicKey: Entry]

  public init(entries: [PublicKey: Entry] = [:]) { self.entries = entries }

  public var relays: [PublicKey: RelayURL] { entries.mapValues(\.relay) }

  /// A look ended. `recent`: what is stored of somebody from the time it asked for; `holders`: the relays known to have
  /// a post.
  public mutating func learn(
    from finds: [Find], plan: OutboxPlan, at unixTime: Int64, recent: (PublicKey) -> [EventID],
    holders: (EventID) -> Set<RelayURL>
  ) {
    entries = entries.filter { plan.follows.contains($0.key) && unixTime - $0.value.found < Self.stay }
    /// The relays somebody is read from without this.
    func chosen(_ author: PublicKey) -> Set<RelayURL> {
      Set(plan.relaysByAuthor[author] ?? []).subtracting(plan.learned[author].map { [$0] } ?? [])
    }
    var posts: [PublicKey: [RelayURL: Int]] = [:]
    for (author, entry) in entries {
      let there = recent(author).count {
        let holders = holders($0)
        return holders.contains(entry.relay) && holders.isDisjoint(with: chosen(author))
      }
      if there > 0 { posts[author] = [entry.relay: there] }
    }
    for find in finds where plan.follows.contains(find.author) && find.createdAt <= unixTime - Self.patience {
      let read = chosen(find.author)
      // For somebody whom no relay is read for, no other one was chosen wrongly.
      guard !read.isEmpty, holders(find.id).isDisjoint(with: read), entries[find.author]?.relay != find.relay else {
        continue
      }
      posts[find.author, default: [:]][find.relay, default: 0] += 1
    }
    for (author, relays) in posts {
      let known = entries[author]?.relay
      // On a tie the one that is read already stays.
      let best = relays.sorted {
        ($0.value, $0.key == known ? 1 : 0, $1.key) > ($1.value, $1.key == known ? 1 : 0, $0.key)
      }
      if let relay = best.first?.key { entries[author] = Entry(relay: relay, found: unixTime) }
    }
  }
}

extension SyncMachine {
  /// The relays somebody is read from because a look found posts there.
  public var learnedRelays: LearnedRelays { reach.learned }

  mutating func takeLearned(_ learned: LearnedRelays, _ output: inout [SyncCommand]) {
    let before = reach.learned.relays
    reach.learned = learned
    if learned.relays != before, account != nil { apply(replan(), &output) }
  }
}
