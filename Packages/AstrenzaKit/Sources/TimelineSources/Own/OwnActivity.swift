import HomeTimeline
import NostrKit
import StoreCore

/// What the account did, from its own stored events: the posts it reacted to and reposted, with the events that say so,
/// which a deletion names to take them back, the people it follows and the posts it pinned and bookmarked. Pure: the
/// caller feeds stored events in any order, as often as they come; only the account's own count.
public struct OwnActivity: Sendable {
  /// The kinds it reads: the follow list, deletions, reposts (kinds 6 and 16), reactions and the lists of pinned posts
  /// and of bookmarks.
  public static let kinds = [RelayLists.contactListKind, 5, 6, 7, 16, PinList.kind, BookmarkList.kind]

  public let account: PublicKey

  /// What the account can do with a post, and take back.
  public enum Mark: Hashable, Sendable {
    case reaction(ReactionEmoji)
    case repost
  }

  /// One reaction or repost of the account.
  private struct Act {
    let post: EventID
    let mark: Mark
    let createdAt: Int64
  }

  private var acts: [EventID: Act] = [:]
  /// The account's reactions and reposts by the post they name, taken-back ones included.
  private var actsByPost: [EventID: [EventID]] = [:]
  /// Everything the account asked to delete, its other events included: a deletion may be stored before what it names.
  private var takenBack: Set<EventID> = []
  /// The newest follow list, and the newest lists of pinned posts and of bookmarks.
  private var followList: Event?
  private var pinList: Event?
  private var bookmarkList: Event?

  /// The people of the newest follow list.
  public var follows: [PublicKey] { followList.map(RelayLists.follows(contactList:)) ?? [] }

  /// The posts of the newest list of pinned ones.
  public var pins: Set<EventID> { Set(pinList.map(PinList.pins(in:))?.map(\.id) ?? []) }

  /// The posts of the newest list of bookmarks.
  public var bookmarks: Set<PostName> { Set(bookmarkList.map(BookmarkList.entries(in:))?.map(\.name) ?? []) }

  public init(account: PublicKey) {
    self.account = account
  }

  /// The emoji of the account's reactions to the post that it did not take back, in the order it gave them.
  public func emoji(on post: EventID) -> [ReactionEmoji] {
    var seen: Set<ReactionEmoji> = []
    return standing(post).sorted { ($0.act.createdAt, $0.id) < ($1.act.createdAt, $1.id) }.compactMap { _, act in
      guard case .reaction(let emoji) = act.mark, seen.insert(emoji).inserted else { return nil }
      return emoji
    }
  }

  /// The account's reposts of the post, or its reactions to it with one emoji: a deletion of all of them takes the mark
  /// back.
  public func events(for mark: Mark, on post: EventID) -> [EventID] {
    standing(post).filter { $0.act.mark == mark }.map(\.id)
  }

  /// The emoji the account reacted with last, each once; not the heart, which has a button.
  public func lastEmoji(_ most: Int) -> [ReactionEmoji] {
    var last: [ReactionEmoji] = []
    for (_, act) in acts.sorted(by: { ($0.value.createdAt, $0.key) > ($1.value.createdAt, $1.key) })
    where last.count < most {
      guard case .reaction(let emoji) = act.mark, emoji != .heart, !last.contains(emoji) else { continue }
      last.append(emoji)
    }
    return last
  }

  private func standing(_ post: EventID) -> [(id: EventID, act: Act)] {
    (actsByPost[post] ?? []).compactMap { id in takenBack.contains(id) ? nil : acts[id].map { (id, $0) } }
  }

  /// Applies stored events; returns the posts whose answers may have changed.
  @discardableResult
  public mutating func apply(_ events: some Sequence<Event>) -> Set<EventID> {
    var changed: Set<EventID> = []
    for event in events where event.pubkey == account {
      if event.kind == 5 {
        for case let id? in event.tags.lazy.filter({ $0.name == "e" }).map({ $0.value.flatMap(EventID.init(hex:)) }) {
          takenBack.insert(id)
          if let act = acts[id] { changed.insert(act.post) }
          // The one no relay took was discarded: the one before it counts as soon as a relay brings it again.
          if pinList?.id == id { pinList = nil }
          if bookmarkList?.id == id { bookmarkList = nil }
        }
      } else if event.kind == RelayLists.contactListKind {
        keep(event, in: \.followList)
      } else if event.kind == PinList.kind {
        keep(event, in: \.pinList)
      } else if event.kind == BookmarkList.kind {
        keep(event, in: \.bookmarkList)
      } else if let act = Self.act(of: event) {
        record(act, as: event.id)
        changed.insert(act.post)
      }
    }
    return changed
  }

  /// Takes over what another reading of the same account's events holds.
  mutating func merge(_ other: OwnActivity) {
    takenBack.formUnion(other.takenBack)
    if let list = other.followList { keep(list, in: \.followList) }
    if let list = other.pinList { keep(list, in: \.pinList) }
    if let list = other.bookmarkList { keep(list, in: \.bookmarkList) }
    for (id, act) in other.acts { record(act, as: id) }
  }

  private mutating func keep(_ list: Event, in newest: WritableKeyPath<Self, Event?>) {
    guard !takenBack.contains(list.id) else { return }
    if self[keyPath: newest].map({ ReplaceableKey.replaces(list, $0) }) ?? true { self[keyPath: newest] = list }
  }

  private mutating func record(_ act: Act, as id: EventID) {
    guard acts.updateValue(act, forKey: id) == nil else { return }
    actsByPost[act.post, default: []].append(id)
  }

  private static func act(of event: Event) -> Act? {
    if let repost = Repost(event: event) {
      return repost.target.map { Act(post: $0.id, mark: .repost, createdAt: event.createdAt) }
    }
    // A "-" is a dislike (NIP-25): it is no mark.
    guard let emoji = ReactionEmoji(reaction: event, loadable: HomeTimelineSource.isLoadable),
      let post = HomeActivity.target(of: event)?.id
    else { return nil }
    return Act(post: post, mark: .reaction(emoji), createdAt: event.createdAt)
  }
}
