import NostrKit
import PushCore
import RelayCore
import StoreCore
import SyncCore

/// What the store of an account has for push servers, read off the main actor.
enum PushLists {
  /// In the order of the account's list: a server may watch only the first of them.
  @MainActor
  static func readRelays(of account: PublicKey, in backend: any AccountBackend) async -> [RelayURL] {
    guard let store = try? backend.timelineStore(for: account) else { return [] }
    return ReadRule.readRelays(of: account, lists: await events(of: account, [RelayLists.relayListKind], in: store))
  }

  /// The account's newest lists, as it signed them.
  @MainActor
  static func newest(of account: PublicKey, in backend: any AccountBackend) async -> [Event] {
    guard let store = try? backend.timelineStore(for: account) else { return [] }
    let events = await events(of: account, PushRun.listKinds, in: store)
    return PushRun.listKinds.compactMap { RouteDiscovery.newest(events, kind: $0)[account] }
  }

  @concurrent
  private nonisolated static func events(
    of account: PublicKey, _ kinds: [Int], in store: any EventStore & Sendable
  ) async -> [Event] {
    (try? store.events(matching: Filter(authors: [account], kinds: kinds))) ?? []
  }
}
