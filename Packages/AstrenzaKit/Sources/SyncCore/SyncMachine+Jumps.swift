import RelayCore

/// Where the timeline jumps: at the absences, when the app did not read (docs/spec.md, H3). A gap that began with one
/// begins a little earlier, for a stream counts as read only up to a minute before the last message heard
/// (`SyncConfig.liveOverlap`), and on a quiet relay that is a while ago. A marker at that second stood below the last
/// posts read: on the screen of whoever comes back to them, where nothing goes in (R11), so nobody ever saw it. A gap
/// that began long before, of somebody whose relay was gone already, is no jump: its marker stands at its own beginning.
extension SyncMachine {
  /// A gap that begins at most so many seconds before the app stopped reading began with it: a quiet relay is heard once
  /// in two minutes (`ConnectionConfig.pingInterval`), its stream counts as read up to a minute before, and a phone takes
  /// a while to tell that its network went.
  static let heardWithin: Int64 = 300

  /// Whether the gap began when the app stopped reading.
  public static func begins(_ gap: ClosedRange<Int64>, with absence: ClosedRange<Int64>) -> Bool {
    gap.contains(absence.lowerBound) && gap.lowerBound >= absence.lowerBound - heardWithin
  }

  /// The app is in front and has a network.
  var isReading: Bool { pathAvailable && foreground }

  /// The app went to the background or came back, or the network did.
  mutating func notingAbsence(_ change: (inout Self) -> Void) {
    let wasReading = isReading
    change(&self)
    guard isReading != wasReading else { return }
    if !isReading {
      reach.away.removeAll { $0.upperBound < reachStart }
      reach.away.append(unixNow...unixNow)
    } else if let last = reach.away.popLast() {
      reach.away.append(last.lowerBound...max(last.lowerBound, unixNow))
    }
  }

  /// At the start of Home: the run of the app before this one read up to the newest second a relay is covered to. One
  /// that was ended while it read recorded no stream; the newest post read then says where the list jumps
  /// (`HomeGapJumps`).
  mutating func noteLastRun() {
    let newest = coverage.ranges.values.lazy.flatMap(\.values).compactMap(\.last?.upperBound).max()
    guard shownFrom == nil, let newest, newest <= unixNow - config.liveOverlap else { return }
    reach.away = [newest + config.liveOverlap...unixNow]
  }

  /// The absences a row of the report began with, oldest first, and always the last one.
  public func jumps(in report: GapReport) -> [ClosedRange<Int64>] {
    let rows = report.rows
    return reach.away.filter { absence in
      absence == reach.away.last || rows.contains { Self.begins($0, with: absence) }
    }
  }

  /// Where to cut the report's rows: somebody's hole from long before an absence and everybody's of the absence are one
  /// union. One row for both would either hide the absence below what was read or show the old hole at its place.
  func cuts(in report: GapReport) -> [Int64] {
    let rows = report.rows
    let cuts = reach.away.compactMap { absence -> Int64? in
      guard let row = rows.first(where: { $0.contains(absence.lowerBound) }), !Self.begins(row, with: absence)
      else { return nil }
      return report.missing.values.lazy.joined().filter { Self.begins($0, with: absence) }.map(\.lowerBound).min()
    }
    return Set(cuts).sorted()
  }
}
