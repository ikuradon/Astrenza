import AstrenzaCore
import NostrKit
import RelayCore

/// A range to page: the authors on one relay from `since` to `until`.
struct RangePlan: Hashable, Sendable {
  let relay: RelayURL
  let purpose: SyncRange.Purpose
  var authors: [PublicKey]
  var since: Int64
  var until: Int64
  /// The gap fills it pages for (`SyncMachine.fills`), none for a resume.
  var fills: [Int] = []
  /// A fill's piece: its queue (`FillQueue`), the pages the fill has left on the relay and when its time there runs
  /// out (nil: the config's, from when it starts).
  var queue: Int?
  var maxPages: Int?
  var deadline: Instant?

  /// It pages what `other` pages (whatever fills asked for them).
  func pages(as other: RangePlan) -> Bool {
    relay == other.relay && purpose == other.purpose && authors == other.authors && since == other.since
      && until == other.until
  }
}
