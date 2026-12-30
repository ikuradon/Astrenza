import NostrKit
import RelayCore

/// What discovery found for a read-only account.
public struct DiscoveryResult: Hashable, Sendable {
  public let account: PublicKey
  /// From the account's newest kind 3 (empty without one).
  public var follows: [PublicKey] = []
  /// The account's kind 10002 read relays (marked `read` or unmarked), usable ones only, without the index relays.
  public var ownReadRelays: [RelayURL] = []
  /// One route per followed author, with its source, and the account's own (its write relays, where Home reads its own
  /// posts).
  public var routes: [PublicKey: AuthorRoute] = [:]
  /// The account's newest kind 0, for the entry screen.
  public var profile: Event?
  /// The follows are those a list of the account names, not its own: it is one of them only when the list says so.
  public var isList = false
  public var answers = Answers.enough

  /// Who answered the question for the account's own lists. Only an answer can say that it has none.
  public enum Answers: Hashable, Sendable {
    /// Every relay did, or there is a follow list.
    case enough
    /// Some did, and none had a follow list: one that did not may have it.
    case some
    /// No relay did.
    case none
  }

  public init(account: PublicKey) {
    self.account = account
  }

  /// Whose posts Home shows: the follows and the account itself, followed by itself or not.
  public var homeAuthors: [PublicKey] {
    isList || follows.contains(account) ? follows : follows + [account]
  }
}
