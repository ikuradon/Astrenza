import HomeTimeline
import NostrKit
import Store
import StoreCore
import TimelineSources

/// The position in the account's store: the anchor in `timeline_anchor`, and the read state (the read marker and the
/// unread range, `ReadStateStore`) in `read_marker` rows, of the timeline named "home" (schema v1: no migration), or of
/// one the user defined (`UserTimeline.place`). The anchor is its own write: a crash between the two changes a count,
/// never where the restore lands.
struct StoredHomePosition: HomePositionStore {
  static let home = "home"
  let store: GRDBStore
  let account: PublicKey
  var timeline = Self.home

  func homePosition() throws -> HomeSavedPosition? {
    guard let anchor = try store.anchor(account: account, timeline: timeline) else { return nil }
    let state = try store.readState(account: account, timeline: timeline)
    return HomeSavedPosition(post: anchor.eventID, offset: anchor.offset, state: state)
  }

  /// The anchor, then the read state: read, changed where the position has its parts, and written whole, since
  /// `saveReadState` replaces every part and removes the ones it is not given.
  func saveHomePosition(_ position: HomeSavedPosition) throws {
    try store.saveAnchor(
      Store.TimelineAnchor(eventID: position.post, offset: position.offset), account: account,
      timeline: timeline)
    let stored = try store.readState(account: account, timeline: timeline)
    try store.saveReadState(position.readState(over: stored), account: account, timeline: timeline)
  }
}
