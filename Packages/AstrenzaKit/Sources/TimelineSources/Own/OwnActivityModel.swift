import HomeTimeline
import NostrKit
import Observation
import StoreCore

/// `OwnActivity` for the action buttons of the rows and the reactions under an opened post: a view that reads one of its
/// answers is drawn again only when that answer for its own post changes. Each post asked about has its own observed
/// marks, because an observed dictionary would draw every row of the list again at each tap.
@MainActor @Observable
public final class OwnActivityModel {
  @MainActor @Observable
  final class Marks {
    fileprivate(set) var emoji: [ReactionEmoji]
    /// The heart is one of them: apart, so that another emoji draws no row again.
    fileprivate(set) var reacted: Bool
    fileprivate(set) var reposted: Bool

    fileprivate init(_ shown: Shown) { (emoji, reacted, reposted) = (shown.emoji, shown.reacted, shown.reposted) }
  }

  fileprivate struct Shown {
    var emoji: [ReactionEmoji]
    var reposted: Bool
    var reacted: Bool { emoji.contains(.heart) }
  }

  @ObservationIgnored private var activity: OwnActivity
  /// What taps ask for, shown from the tap on (`expect`): whether the post has the mark.
  @ObservationIgnored private var expected: [EventID: [OwnActivity.Mark: Bool]] = [:]
  @ObservationIgnored private var marks: [EventID: Marks] = [:]

  /// What the store holds of it is read: the buttons say what the account did.
  public private(set) var isRead = false

  /// The people the account follows, by its newest stored list.
  public private(set) var follows: Set<PublicKey> = []
  /// The posts it pinned, by the newest stored list of them.
  public private(set) var pins: Set<EventID> = []
  /// The posts it bookmarked, by the newest stored list of them, and what taps ask for.
  public private(set) var bookmarks: Set<PostName> = []
  @ObservationIgnored private var expectedBookmarks: [PostName: Bool] = [:]

  public init(account: PublicKey) {
    activity = OwnActivity(account: account)
  }

  public var account: PublicKey { activity.account }

  /// Whether the account's heart on the post is filled: another emoji does not fill it.
  public func isReacted(_ post: EventID) -> Bool { marks(of: post).reacted }

  /// The emoji the account reacted to the post with.
  public func emoji(on post: EventID) -> [ReactionEmoji] { marks(of: post).emoji }

  /// Whether the account reposted the post.
  public func isReposted(_ post: EventID) -> Bool { marks(of: post).reposted }

  /// The account's events a deletion names to take the mark back. Not observed: read at the tap.
  public func events(for mark: OwnActivity.Mark, on post: EventID) -> [EventID] { activity.events(for: mark, on: post) }

  /// The emoji the account reacted with last. Not observed: read when the sheet to choose one opens.
  public func lastEmoji(_ most: Int) -> [ReactionEmoji] { activity.lastEmoji(most) }

  /// The button shows what the tap asked for at once, before the event is signed and stored, until `settle`.
  public func expect(_ mark: OwnActivity.Mark, _ isSet: Bool, on post: EventID) {
    expected[post, default: [:]][mark] = isSet
    refresh([post])
  }

  /// The tap was carried out or failed: the button shows what the account's events say again.
  public func settle(_ mark: OwnActivity.Mark, on post: EventID) {
    guard expected[post]?.removeValue(forKey: mark) != nil else { return }
    if expected[post]?.isEmpty == true { expected[post] = nil }
    refresh([post])
  }

  /// The menus say at once what the tap on a bookmark asked for, until `settleBookmarks`.
  public func expectBookmark(_ post: PostName, _ isSet: Bool) {
    expectedBookmarks[post] = isSet
    refreshLists()
  }

  /// The taps were carried out or failed: the menus say what the newest list holds again.
  public func settleBookmarks(_ posts: some Sequence<PostName>) {
    for post in posts { expectedBookmarks[post] = nil }
    refreshLists()
  }

  /// Applies events of the account that are stored, or about to be; the same event may come again from the store.
  public func apply(_ events: [Event]) {
    refresh(activity.apply(events))
    let lists = [RelayLists.contactListKind, PinList.kind, BookmarkList.kind, 5]
    if events.contains(where: { lists.contains($0.kind) }) { refreshLists() }
  }

  /// Reads the account's own events from the store, then follows `events`, the batches stored from now on, until the
  /// task is cancelled or they end. Subscribe `events` before the call, so nothing stored during the read is missed.
  public func follow(store: any EventStore & Sendable, events: AsyncStream<[Event]>) async {
    var stored = await Self.read(store, account: account)
    guard !Task.isCancelled else { return }
    stored.merge(activity)
    activity = stored
    refresh(marks.keys)
    refreshLists()
    if !isRead { isRead = true }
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
    let new = Marks(shown(post))
    marks[post] = new
    return new
  }

  private func shown(_ post: EventID) -> Shown {
    var shown = Shown(emoji: activity.emoji(on: post), reposted: !activity.events(for: .repost, on: post).isEmpty)
    for (mark, isSet) in expected[post] ?? [:] {
      switch mark {
      case .repost: shown.reposted = isSet
      case .reaction(let emoji):
        if !isSet {
          shown.emoji.removeAll { $0 == emoji }
        } else if !shown.emoji.contains(emoji) {
          shown.emoji.append(emoji)
        }
      }
    }
    return shown
  }

  private func refreshLists() {
    let (people, posts) = (Set(activity.follows), activity.pins)
    if people != follows { follows = people }
    if posts != pins { pins = posts }
    var kept = activity.bookmarks
    for (post, isSet) in expectedBookmarks { if isSet { kept.insert(post) } else { kept.remove(post) } }
    if kept != bookmarks { bookmarks = kept }
  }

  /// Sets only what changed: setting an equal value would draw the row again.
  private func refresh(_ posts: some Sequence<EventID>) {
    for post in posts {
      guard let marks = marks[post] else { continue }
      let shown = shown(post)
      if marks.emoji != shown.emoji { marks.emoji = shown.emoji }
      if marks.reacted != shown.reacted { marks.reacted = shown.reacted }
      if marks.reposted != shown.reposted { marks.reposted = shown.reposted }
    }
  }
}
