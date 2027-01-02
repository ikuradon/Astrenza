import NostrKit
import StoreCore
import SyncCore
import TimelineSources

/// The author's pinned posts (docs/spec.md, "Profile"), above the posts of the "Posts" list.
extension ProfileTimelineModel {
  /// A batch the store inserted says something about them: a newer list, a post one of them was missing, or one its
  /// author deleted.
  func changesPins(_ batch: [Event]) -> Bool {
    pins.concerns(batch) || batch.contains { $0.pubkey == author && ($0.kind == PinList.kind || $0.kind == 5) }
  }

  func take(_ read: ProfilePins) {
    pins = read
    posts?.setPins(read)
  }

  /// Hands the list those the store has; the ones it lacks.
  @discardableResult
  func readPins() async -> [EventID: NoteHints] {
    guard author != nil, let feed, let pins = try? await feed.pins(), self.feed === feed else { return [:] }
    take(pins)
    return pins.missing
  }

  /// Asks for `missing` by id, as for a quoted post, once.
  func lookUpPins(_ missing: [EventID: NoteHints]) async {
    guard let feed, let sync, !missing.isEmpty else { return }
    let hints = Dictionary(uniqueKeysWithValues: missing.map { (PostName.id($0), $1) })
    let ended = await sync.lookUpNotes(Array(hints.keys), hints: hints, tapped: false)
    if !ended.found.isEmpty, self.feed === feed { await readPins() }
  }
}
