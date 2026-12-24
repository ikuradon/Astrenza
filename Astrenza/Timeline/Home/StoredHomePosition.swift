import Foundation
import HomeTimeline
import NostrKit
import Store
import StoreCore
import TimelineSources

/// The position in the account's store: the anchor in `timeline_anchor`, and the read state (the read marker and the
/// unread range, `ReadStateStore`) in `read_marker` rows, of the timeline named "home" (schema v1: no migration), or of
/// one the user defined (`UserTimeline.place`). The anchor is its own write: a crash between the two changes a count,
/// never where the restore lands. A timeline with posts of its own also keeps how far down it went, with the account's
/// settings.
struct StoredHomePosition: HomePositionStore {
  static let home = "home"
  let store: GRDBStore
  let account: PublicKey
  var timeline = Self.home

  func homePosition() throws -> HomeSavedPosition? {
    guard let anchor = try store.anchor(account: account, timeline: timeline) else { return nil }
    let state = try store.readState(account: account, timeline: timeline)
    let floor = try store.accountSettings(name: Self.floorName(timeline), account: account)
    return HomeSavedPosition(
      post: anchor.eventID, offset: anchor.offset, state: state,
      floor: floor.flatMap { String(data: $0, encoding: .utf8) }.flatMap { Int64($0) })
  }

  /// The anchor, then the read state: read, changed where the position has its parts, and written whole, since
  /// `saveReadState` replaces every part and removes the ones it is not given. The depth goes first: a place below it
  /// would not be restored.
  func saveHomePosition(_ position: HomeSavedPosition) throws {
    if let floor = position.floor {
      try store.saveAccountSettings(Data("\(floor)".utf8), name: Self.floorName(timeline), account: account)
    }
    try store.saveAnchor(
      Store.TimelineAnchor(eventID: position.post, offset: position.offset), account: account,
      timeline: timeline)
    let stored = try store.readState(account: account, timeline: timeline)
    try store.saveReadState(position.readState(over: stored), account: account, timeline: timeline)
  }

  /// A timeline that is gone leaves nothing behind.
  static func delete(_ timeline: String, of account: PublicKey, in store: GRDBStore) throws {
    try store.deletePlace(account: account, timeline: timeline)
    try store.removeAccountSettings(name: floorName(timeline), account: account)
  }

  private static func floorName(_ timeline: String) -> String { "floor-\(timeline)" }
}
