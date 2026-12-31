import NostrKit
import RelayCore
import StoreCore

/// What this device knows of relays without asking anybody, for the advice on the account's own list (Compose's
/// `RelayAdvice`). Every number was counted for something else already.
public struct RelayRecord: Hashable, Sendable {
  /// The posts of the account a relay refused, the newest ones in a row, and what it said to the last.
  public struct Refusals: Hashable, Sendable {
    public var posts: Int
    public var words: String

    public init(posts: Int, words: String) { (self.posts, self.words) = (posts, words) }
  }

  /// How long a relay was tried in vain while others opened, in seconds (`GoneRelays`).
  public var silent: [RelayURL: Int64] = [:]
  public var refusals: [RelayURL: Refusals] = [:]
  /// Relays that could be added: they take anybody, for nothing, and nothing speaks against them now.
  public var offered: Set<RelayURL> = []
  /// Where each followed person writes, as far as they have a relay list.
  public var writers: [[RelayURL]] = []
  /// "My relays only" is on.
  public var readsOwnRelays = false

  public init() {}

  /// The refusals of each relay among the account's posts, given newest first.
  public static func refusals(of posts: [[OutboxRelay]]) -> [RelayURL: Refusals] {
    var refusals: [RelayURL: Refusals] = [:]
    var taking: Set<RelayURL> = []
    for relay in posts.joined() where !taking.contains(relay.relay) {
      switch relay.progress {
      case .taken: taking.insert(relay.relay)
      case .refused: refusals[relay.relay, default: Refusals(posts: 0, words: relay.reason ?? "")].posts += 1
      // It did not answer, or not yet: that says nothing of what it takes.
      case .waiting, .givenUp: break
      }
    }
    return refusals
  }
}
