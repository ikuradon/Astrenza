import AlertCore
import NostrKit
import PushCore
import RelayCore
import StoreCore
import SyncCore
import TimelineSources

/// What the store of an account has for push servers, read off the main actor.
enum PushLists {
  /// The relays the account reads, in the order of its list, as a server may watch only the first of them, and those
  /// its messages come to.
  @MainActor
  static func relays(
    of account: PublicKey, in backend: any AccountBackend
  ) async -> (read: [RelayURL], messages: [RelayURL]) {
    guard let store = try? backend.timelineStore(for: account) else { return ([], []) }
    let lists = await events(of: account, [RelayLists.relayListKind, RelayLists.messageRelayKind], in: store)
    let messages = MessageRoutes.relays(of: account, lists: lists)
    return (
      ReadRule.readRelays(of: account, lists: lists),
      messages.isEmpty ? MessageRoutes.readRelays(of: account, lists: lists) : messages
    )
  }

  /// The account's newest lists, as it signed them.
  @MainActor
  static func newest(of account: PublicKey, in backend: any AccountBackend) async -> [Event] {
    guard let store = try? backend.timelineStore(for: account) else { return [] }
    let events = await events(of: account, PushWish.allListKinds, in: store)
    return PushWish.allListKinds.compactMap { RouteDiscovery.newest(events, kind: $0)[account] }
  }

  /// Where each of the last `limit` things was seen that the account is told of, as it chose now.
  @MainActor
  static func relaysOfLast(
    _ limit: Int, for choices: AlertChoices, of account: PublicKey, in backend: any AccountBackend, now: Int64
  ) async -> [Set<RelayURL>] {
    guard let store = try? backend.timelineStore(for: account) else { return [] }
    let feed = MentionsFeed(store: store, account: account)
    let follows = await AccountSession.follows(of: account, in: store)
    return (try? await feed.relaysOfLast(limit, for: choices, follows: follows, now: now)) ?? []
  }

  @concurrent
  private nonisolated static func events(
    of account: PublicKey, _ kinds: [Int], in store: any EventStore & Sendable
  ) async -> [Event] {
    (try? store.events(matching: Filter(authors: [account], kinds: kinds))) ?? []
  }
}
