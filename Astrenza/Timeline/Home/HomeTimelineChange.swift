import HomeTimeline
import NostrKit
import TimelineSpikeKit

/// A deliberate break of the home timeline's rules, which the real-data workload must catch.
enum HomeTimelineMutant: String, Sendable {
  /// A deletion removes a shown post at once, ignoring R11 and the momentum hold.
  case deletionsAtOnce
  /// A profile resolve grows its row by a name line, announced as content-only (the layout policy broken).
  case resolveGrowsRow
  /// The materializer's bounds follow deletions: a post next to a removed row that still waits on screen is a top
  /// insert or an append and moves shown rows.
  case boundsFollowDeletions
  /// A repost's card grows by 40 pt when its note resolves, announced as content-only (the layout policy broken).
  case repostCardGrows
  /// The read marker does not follow the reading position: the unread badge and "N new" ignore reading up.
  case unreadIgnoresReading
  /// A relaunch restores the post right below the saved one, at the saved offset.
  case restoreOffByOne
}

/// A top insert the list holds during a momentum: the posts it brings, shown in order when it is released.
struct HomeHeldWork: TimelineHeldWork {
  let ids: [EventID]

  var rowID: TimelineRowID { TimelineRowID("") }
  var request: Int? { nil }
  var kind: GrowthHoldItemKind { .insert }
  var count: Int? { ids.count }
  var points: Double? { nil }
  var changesStructure: Bool { true }
  var isResolve: Bool { false }
}

/// A late change of the home timeline (rule R11): a post landing below a shown row, or the removal of a shown post a
/// stored deletion removed.
enum HomeLateChange: TimelineLateChange, Hashable {
  case insert(EventID, after: TimelineRowID?)
  case remove(TimelineRowID)

  var latePosition: TimelineLatePosition? {
    switch self {
    case .insert(_, let after): after.map { .below($0) } ?? .top
    case .remove(let id): .row(id)
    }
  }

  var insertedCount: Int? {
    if case .insert = self { return 1 }
    return nil
  }

  func retargeted(below removed: TimelineRowID, to replacement: TimelineRowID?) -> HomeLateChange? {
    guard case .insert(let id, let after) = self, after == removed else { return nil }
    return .insert(id, after: replacement)
  }
}
