import RelayCore

/// Where the timeline jumps: at the moments the app stopped reading (docs/spec.md, H3). The gap itself begins earlier,
/// for a stream counts as read only up to a minute before the last message heard (`SyncConfig.liveOverlap`), and on a
/// quiet relay that is a while ago. A marker at that second stood below the last posts read: on the screen of whoever
/// comes back to them, where nothing goes in (R11), so nobody ever saw it.
extension SyncMachine {
  /// The app goes to the background, or there is no network any more.
  mutating func stopsReading() {
    reach.stopped.removeAll { $0 < reachStart }
    if unixNow > reach.stopped.last ?? .min { reach.stopped.append(unixNow) }
  }

  /// The moments inside the report's gaps, oldest first: up to there the timeline shows what came before.
  public func jumps(in report: GapReport) -> [Int64] {
    let rows = report.rows
    return reach.stopped.filter { second in rows.contains { $0.contains(second) } }
  }
}
