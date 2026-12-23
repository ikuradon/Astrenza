import NostrKit
import Observation
import StoreCore

/// `OwnActivity` for the action buttons of the rows: a view that reads `isReacted` or `isReposted` is drawn again only
/// when the answer for its own post changes. Each post asked about has its own observed marks, because an observed
/// dictionary would draw every row of the list again at each tap.
@MainActor @Observable
public final class OwnActivityModel {
  @MainActor @Observable
  final class Marks {
    fileprivate(set) var reacted: Bool
    fileprivate(set) var reposted: Bool

    init(reacted: Bool, reposted: Bool) {
      self.reacted = reacted
      self.reposted = reposted
    }
  }

  /// What a tap on a post asks for, shown from the tap on (`expect`).
  public enum Expectation: Hashable, Sendable {
    case reacted(Bool)
    case reposted(Bool)
  }

  @ObservationIgnored private var activity: OwnActivity
  @ObservationIgnored private var expected: [EventID: Expectation] = [:]
  @ObservationIgnored private var marks: [EventID: Marks] = [:]

  /// The people the account follows, by its newest stored list.
  public private(set) var follows: Set<PublicKey> = []

  public init(account: PublicKey) {
    activity = OwnActivity(account: account)
  }

  public var account: PublicKey { activity.account }

  /// Whether the account's heart on the post is filled.
  public func isReacted(_ post: EventID) -> Bool { marks(of: post).reacted }

  /// Whether the account reposted the post.
  public func isReposted(_ post: EventID) -> Bool { marks(of: post).reposted }

  /// The account's reactions a deletion names to take the heart back. Not observed: read at the tap.
  public func reactions(to post: EventID) -> [EventID] { activity.reactions(to: post) }

  /// The account's reposts a deletion names to take the repost back. Not observed: read at the tap.
  public func reposts(of post: EventID) -> [EventID] { activity.reposts(of: post) }

  /// The button shows what the tap asked for at once, before the event is signed and stored, until `settle`.
  public func expect(_ expectation: Expectation, of post: EventID) {
    expected[post] = expectation
    refresh([post])
  }

  /// The tap was carried out or failed: the button shows what the account's events say again.
  public func settle(_ post: EventID) {
    if expected.removeValue(forKey: post) != nil { refresh([post]) }
  }

  /// Applies events of the account that are stored, or about to be; the same event may come again from the store.
  public func apply(_ events: [Event]) {
    refresh(activity.apply(events))
    if events.contains(where: { $0.kind == RelayLists.contactListKind }) { refreshFollows() }
  }

  /// Reads the account's own events from the store, then follows `events`, the batches stored from now on, until the
  /// task is cancelled or they end. Subscribe `events` before the call, so nothing stored during the read is missed.
  public func follow(store: any EventStore & Sendable, events: AsyncStream<[Event]>) async {
    var stored = await Self.read(store, account: account)
    guard !Task.isCancelled else { return }
    stored.merge(activity)
    activity = stored
    refresh(marks.keys)
    refreshFollows()
    for await batch in events { apply(batch) }
  }

  /// Off the main actor: an account may have reacted to thousands of posts. A failed read leaves the buttons empty, as
  /// for a post the account did nothing to; what is stored later still shows.
  @concurrent nonisolated private static func read(
    _ store: any EventStore & Sendable, account: PublicKey
  ) async -> OwnActivity {
    var activity = OwnActivity(account: account)
    let own = try? store.events(matching: Filter(authors: [account], kinds: OwnActivity.kinds))
    activity.apply(own ?? [])
    return activity
  }

  private func marks(of post: EventID) -> Marks {
    if let known = marks[post] { return known }
    let (reacted, reposted) = shown(post)
    let new = Marks(reacted: reacted, reposted: reposted)
    marks[post] = new
    return new
  }

  private func shown(_ post: EventID) -> (reacted: Bool, reposted: Bool) {
    let (reacted, reposted) = (activity.isReacted(post), activity.isReposted(post))
    return switch expected[post] {
    case .reacted(let expected): (expected, reposted)
    case .reposted(let expected): (reacted, expected)
    case nil: (reacted, reposted)
    }
  }

  private func refreshFollows() {
    let new = Set(activity.follows)
    if new != follows { follows = new }
  }

  /// Sets only what changed: setting an equal value would draw the row again.
  private func refresh(_ posts: some Sequence<EventID>) {
    for post in posts {
      guard let marks = marks[post] else { continue }
      let (reacted, reposted) = shown(post)
      if marks.reacted != reacted { marks.reacted = reacted }
      if marks.reposted != reposted { marks.reposted = reposted }
    }
  }
}
