import Foundation
import NostrKit

/// How far down a timeline with posts of its own went when it was left, one `account_settings` row per timeline: what is
/// missing above it is a gap, for everybody it shows alike. The store knows of it because a clean-up raises it in the
/// step that deletes what lies below (`GRDBStore.evict`).
public enum TimelineDepth {
  static let settingsPrefix = "floor-"

  static func value(_ second: Int64) -> Data { Data("\(second)".utf8) }

  static func second(_ value: Data) -> Int64? { String(data: value, encoding: .utf8).flatMap { Int64($0) } }
}

extension GRDBStore {
  /// The oldest second the timeline showed; nil: it was never left, or has none.
  public func depth(of timeline: String, account: PublicKey) throws -> Int64? {
    try accountSettings(name: TimelineDepth.settingsPrefix + timeline, account: account).flatMap(TimelineDepth.second)
  }

  /// `nil` forgets it.
  public func saveDepth(_ second: Int64?, of timeline: String, account: PublicKey) throws {
    let name = TimelineDepth.settingsPrefix + timeline
    guard let second else { return try removeAccountSettings(name: name, account: account) }
    try saveAccountSettings(TimelineDepth.value(second), name: name, account: account)
  }
}
