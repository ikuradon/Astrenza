import NostrKit
import StoreCore

/// What the account did, from its own stored events: the posts it reacted to and reposted, with the events that say so,
/// which a deletion names to take them back, and the people it follows. Pure: the caller feeds stored events in any order, as
/// often as they come; only the account's own count.
public struct OwnActivity: Sendable {
  /// The kinds it reads: the follow list, deletions, reposts (kinds 6 and 16) and reactions.
  public static let kinds = [RelayLists.contactListKind, 5, 6, 7, 16]

  public let account: PublicKey

  /// One reaction or repost of the account.
  private struct Act {
    let post: EventID
    let isRepost: Bool
  }

  private var acts: [EventID: Act] = [:]
  /// The account's reactions and reposts by the post they name, taken-back ones included.
  private var actsByPost: [EventID: [EventID]] = [:]
  /// Everything the account asked to delete, its other events included: a deletion may be stored before what it names.
  private var takenBack: Set<EventID> = []
  /// The newest follow list.
  private var followList: Event?

  /// The people of the newest follow list.
  public var follows: [PublicKey] { followList.map(RelayLists.follows(contactList:)) ?? [] }

  public init(account: PublicKey) {
    self.account = account
  }

  /// Whether the account likes the post: a reaction it did not take back, unless it is a "-".
  public func isReacted(_ post: EventID) -> Bool { !reactions(to: post).isEmpty }

  public func isReposted(_ post: EventID) -> Bool { !reposts(of: post).isEmpty }

  /// The account's reactions that fill the post's heart: a deletion of all of them takes the heart back.
  public func reactions(to post: EventID) -> [EventID] { standing(post, reposts: false) }

  /// The account's reposts of the post: a deletion of all of them takes the repost back.
  public func reposts(of post: EventID) -> [EventID] { standing(post, reposts: true) }

  private func standing(_ post: EventID, reposts: Bool) -> [EventID] {
    (actsByPost[post] ?? []).filter { acts[$0]?.isRepost == reposts && !takenBack.contains($0) }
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
        }
      } else if event.kind == RelayLists.contactListKind {
        keep(event)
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
    if let list = other.followList { keep(list) }
    for (id, act) in other.acts { record(act, as: id) }
  }

  private mutating func keep(_ list: Event) {
    if followList.map({ ReplaceableKey.replaces(list, $0) }) ?? true { followList = list }
  }

  private mutating func record(_ act: Act, as id: EventID) {
    guard acts.updateValue(act, forKey: id) == nil else { return }
    actsByPost[act.post, default: []].append(id)
  }

  private static func act(of event: Event) -> Act? {
    if let repost = Repost(event: event) {
      return repost.target.map { Act(post: $0.id, isRepost: true) }
    }
    // A "-" is a dislike (NIP-25): it fills no heart. Any other content, an emoji or none, is a like.
    guard event.kind == 7, event.content != "-" else { return nil }
    // The last `e` tag names the post (NIP-25); some clients put the start of its conversation before it.
    let named = event.tags.reversed().lazy.filter { $0.name == "e" }.compactMap { $0.value.flatMap(EventID.init(hex:)) }
    return named.first.map { Act(post: $0, isRepost: false) }
  }
}
