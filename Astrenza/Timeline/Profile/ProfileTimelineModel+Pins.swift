import NostrKit
import StoreCore
import SyncCore
import TimelineSources

/// The author's pinned posts (docs/spec.md, "Profile"), above the posts of the "Posts" list.
extension ProfileTimelineModel {
  /// A batch the store inserted says something about them: a newer list, or a post its author deleted.
  func changesPins(_ batch: [Event]) -> Bool {
    batch.contains { $0.pubkey == author && ($0.kind == PinList.kind || $0.kind == 5) }
  }

  /// Shows those the store has. `lookingUp`: asks for the others by id, as for a quoted post, once.
  func readPins(lookingUp: Bool = false) async {
    guard author != nil, let feed, let pins = try? await feed.pins(), self.feed === feed else { return }
    posts?.setPins(pins)
    guard lookingUp, let sync, !pins.missing.isEmpty else { return }
    let ended = await sync.lookUpNotes(Array(pins.missing.keys), hints: pins.missing, tapped: false)
    if !ended.found.isEmpty, self.feed === feed { await readPins() }
  }
}
