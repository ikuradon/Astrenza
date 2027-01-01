import HomeTimeline
import NostrKit
import Pictures
import Sync
import SyncCore

/// The account's own lists, which another app may have changed (docs/spec.md, "Relays and data").
extension AccountSession {
  /// Nothing else asks for the mute list (NIP-51, kind 10000), the relays the account searches on (kind 10007), the relays
  /// for messages (kind 10050), the picture servers (kind 10063), its emoji (kind 10030), its pinned posts (kind 10001) and
  /// its bookmarks (kind 10003).
  private static let ownListKinds = [
    MuteItem.listKind, RelayLists.searchListKind, RelayLists.messageRelayKind, PictureServer.listKind,
    EmojiLists.listKind, PinList.kind, BookmarkList.kind,
  ]

  /// Asks every relay of the account for them. The store keeps the newest of each, whatever a relay sends. A question
  /// that runs already is not cut off: this one shares its answers. Ends when the relays had their say.
  @discardableResult
  func askForOwnLists(isPull: Bool = false) -> Task<Void, Never> {
    let (sync, spec) = (sync, QuerySpec.ownLists(Self.ownListKinds, of: account))
    return Task { [weak self] in
      // Once for each pull: a remote signer asks its user, who may have said no to the list that came with this one.
      var triesAgain = isPull
      for await update in await sync.query(spec, readsLocal: false) {
        if case .ended = update { break }
        guard case .stored(let lists) = update else { continue }
        // One relay may be silent for a while: nothing waits for it.
        await self?.take(lists, from: sync)
        if lists.contains(where: { $0.kind == MuteItem.listKind }) { triesAgain = false }
      }
      guard let self, isCurrent(sync) else { return }
      await mutes.readList(isPull: triesAgain)
    }
  }

  /// Who shows any other of these lists follows the store.
  private func take(_ lists: [Event], from sync: any AccountSync) async {
    guard isCurrent(sync) else { return }
    if lists.contains(where: { $0.kind == EmojiLists.listKind }) { writer.emoji.listChanged() }
    if lists.contains(where: { $0.kind == MuteItem.listKind }) { await mutes.readList() }
  }
}
