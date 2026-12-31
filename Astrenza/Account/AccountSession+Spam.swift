import HomeTimeline
import NostrKit
import StoreCore
import Sync
import SyncCore

extension AccountSession {
  /// What anybody's posts, a hashtag's or those a search found, are folded by (docs/spec.md, "Search and hashtags"): as
  /// strongly as the settings say, by the newest follow list the store has. `nil` without one: nobody could be told
  /// from a stranger. Not by `homeAuthors()`: a discovery that found no list ends with the account alone.
  func spamRules(hashtags: [String] = []) async -> SpamRules? {
    let store = try? backend.timelineStore(for: account)
    return await Self.spamRules(of: account, folding: settings.spamFolding, hashtags: hashtags, in: store)
  }

  static func spamRules(
    of account: PublicKey, folding: SyncSettings.SpamFolding, hashtags: [String] = [],
    in store: (any EventStore & Sendable)?
  ) async -> SpamRules? {
    guard folding != .off else { return .off }
    guard let store, let follows = await follows(of: account, in: store) else { return nil }
    return SpamRules(known: follows.union([account]), hashtags: hashtags, foldsManyPosts: folding == .strong)
  }

  /// Whom the newest follow list the store has names; `nil` without one.
  @concurrent
  nonisolated static func follows(
    of account: PublicKey, in store: any EventStore & Sendable
  ) async -> Set<PublicKey>? {
    let filter = Filter(authors: [account], kinds: [RelayLists.contactListKind], limit: 1)
    return try? store.events(matching: filter).first.map { Set(RelayLists.follows(contactList: $0)) }
  }
}
