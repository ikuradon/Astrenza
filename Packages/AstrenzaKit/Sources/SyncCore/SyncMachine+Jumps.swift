import RelayCore

/// A time the app did not read, and which gaps began with it.
public struct TimeAway: Hashable, Sendable {
  /// A gap that begins at most so many seconds before the app stopped reading began with it: a quiet relay is heard once
  /// in two minutes (`ConnectionConfig.pingInterval`), its stream counts as read up to a minute before, and a phone takes
  /// a while to tell that its network went.
  static let heardWithin: Int64 = 300

  /// From when the app stopped reading to when it read again, in Unix seconds.
  public var range: ClosedRange<Int64>
  /// A gap that began with it begins here at the earliest.
  public var gapsFrom: Int64

  public init(_ range: ClosedRange<Int64>, gapsFrom: Int64? = nil) {
    self.range = range
    self.gapsFrom = gapsFrom ?? range.lowerBound - Self.heardWithin
  }

  /// Whether the gap began when the app stopped reading.
  public func began(_ gap: ClosedRange<Int64>) -> Bool {
    gap.contains(range.lowerBound) && gap.lowerBound >= gapsFrom
  }
}

/// Where the timeline jumps: at the absences, when the app did not read (docs/spec.md, H3). A gap that began with one
/// begins a little earlier, for a stream counts as read only up to a minute before the last message heard
/// (`SyncConfig.liveOverlap`), and on a quiet relay that is a while ago. A marker at that second stood below the last
/// posts read: on the screen of whoever comes back to them, where nothing goes in (R11), so nobody ever saw it. A gap
/// that began long before, of somebody whose relay was gone already, is no jump: its marker stands at its own beginning.
extension SyncMachine {
  /// The app is in front and has a network.
  var isReading: Bool { pathAvailable && foreground }

  /// The app went to the background or came back, or the network did.
  mutating func notingAbsence(_ output: inout [SyncCommand], _ change: (inout Self) -> Void) {
    let wasReading = isReading
    change(&self)
    guard isReading != wasReading else { return }
    if !isReading {
      reach.away.removeAll { $0.range.upperBound < reachStart }
      reach.away.append(TimeAway(unixNow...unixNow))
    } else if var last = reach.away.popLast() {
      last.range = last.range.lowerBound...max(last.range.lowerBound, unixNow)
      reach.away.append(last)
    }
    reportReading(&output)
  }

  /// The next run of the app is told by it whether this one was ended while it read (`noteLastRun`).
  func reportReading(_ output: inout [SyncCommand]) {
    guard account != nil, shownFrom == nil else { return }
    output.append(.report(.reading(since: isReading ? unixNow : nil)))
  }

  /// At the start of Home: the run of the app before this one read up to the newest second a relay is covered to.
  /// `since`: it was ended while it read, and had since then. It recorded none of the streams that ran, so everybody's
  /// gap begins then, or when a relay last came back, and the posts of the time between are there. Up to when that was
  /// the newest post read says better than the relays (`HomeGapJumps`).
  mutating func noteLastRun(readSince since: Int64?) {
    let newest = coverage.ranges.values.lazy.flatMap(\.values).compactMap(\.last?.upperBound).max()
    guard shownFrom == nil, let newest else { return }
    let stopped = newest + (since == nil ? config.liveOverlap : 1)
    guard stopped <= unixNow else { return }
    reach.away = [TimeAway(stopped...unixNow)]
    if let since { reach.away[0].gapsFrom = min(reach.away[0].gapsFrom, since) }
  }

  /// The absences a row of the report began with, oldest first, and always the last one.
  public func jumps(in report: GapReport) -> [TimeAway] {
    let rows = report.rows
    return reach.away.filter { away in away == reach.away.last || rows.contains(where: away.began) }
  }

  /// Where to cut the report's rows: somebody's hole from long before an absence and everybody's of the absence are one
  /// union. One row for both would either hide the absence below what was read or show the old hole at its place.
  func cuts(in report: GapReport) -> [Int64] {
    let rows = report.rows
    let cuts = reach.away.compactMap { away -> Int64? in
      guard let row = rows.first(where: { $0.contains(away.range.lowerBound) }), !away.began(row) else { return nil }
      return report.missing.values.lazy.joined().filter(away.began).map(\.lowerBound).min()
    }
    return Set(cuts).sorted()
  }
}
