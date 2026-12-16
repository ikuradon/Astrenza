import HomeTimeline
import NostrKit
import Store
import TimelineSources

/// The position in the account's store: the anchor in `timeline_anchor` and the read marker in `read_marker`, rows of
/// the timeline named "home" (schema v1: no migration).
struct StoredHomePosition: HomePositionStore {
  static let timeline = "home"
  let store: GRDBStore
  let account: PublicKey

  func homePosition() throws -> HomeSavedPosition? {
    guard let anchor = try store.anchor(account: account, timeline: Self.timeline) else { return nil }
    let marker = try store.readMarker(account: account, timeline: Self.timeline)
    return HomeSavedPosition(
      post: anchor.eventID, offset: anchor.offset,
      marker: marker.map { HomeOrder(createdAt: $0.createdAt, id: $0.eventID) })
  }

  func saveHomePosition(_ position: HomeSavedPosition) throws {
    try store.saveAnchor(
      Store.TimelineAnchor(eventID: position.post, offset: position.offset), account: account,
      timeline: Self.timeline)
    if let marker = position.marker {
      try store.saveReadMarker(
        ReadMarker(eventID: marker.id, createdAt: marker.createdAt), account: account, timeline: Self.timeline)
    }
  }
}
