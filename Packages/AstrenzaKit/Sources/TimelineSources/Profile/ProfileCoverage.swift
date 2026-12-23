import Foundation
import RelayCore
import StoreCore
import SyncCore

/// What a profile list shows from the coverage of the author's posts (decision 0002, "Profiles"): the shown floor, the
/// stretches whose posts may be missing and the end row's state. Pure: the profile's model reads the coverage
/// (`Sync.queryCoverage`) when the list is built and after each of its queries ended, and hands it here; the profile
/// workload does the same with its own.
public struct ProfileCoverage {
  /// The shown floor S: the lowest covered point. The author's stored posts older than the second below it wait until
  /// it falls; `nil` while nothing is covered (every stored post shows). It only falls: a coverage that shrinks (a
  /// retention, a relay that answers for the first time) never raises it, so no shown post leaves for it and no post
  /// that showed would wait.
  public private(set) var floor: Int64?
  /// The covered ranges read last. What an earlier read held and this one lacks is a hole: a relay that did not answer
  /// then and does now may hold posts there.
  private(set) var covered: [ClosedRange<Int64>] = []
  /// The `profileFloorRises` mutant.
  let mutant: HomeTimelineMutant?

  public init(mutant: HomeTimelineMutant? = nil) {
    self.mutant = mutant
  }

  /// What a coverage read changed.
  public struct Change: Equatable {
    /// The seconds newly shown below the floor, which fell: its stored posts show now.
    public internal(set) var proven: ClosedRange<Int64>?
    /// The read covers a second the ones before did not.
    public internal(set) var grew = false
  }

  /// Takes the covered ranges read now.
  public mutating func take(_ ranges: [ClosedRange<Int64>]) -> Change {
    let read = ClosedRange.merged(ranges)
    var change = Change()
    change.grew = grows(read)
    covered = read
    guard let lowest = read.first?.lowerBound else { return change }
    guard let floor else {
      self.floor = lowest
      return change
    }
    if lowest < floor {
      self.floor = lowest
      change.proven = Self.shownSecond(below: lowest)...Self.shownSecond(below: floor) - 1
    } else if mutant == .profileFloorRises, let readLowest = read.first?.lowerBound, readLowest > floor {
      self.floor = readLowest
    }
    return change
  }

  /// Whether `ranges` cover a second the last read did not.
  public func grows(_ ranges: [ClosedRange<Int64>]) -> Bool {
    ranges.contains { !GapReport.subtract(covered, from: $0).isEmpty }
  }

  /// The oldest second shown above `floor`: the second below it too. A query range cut short claims from the second
  /// after its oldest fetched post, since more posts may share that second; the posts it fetched there are stored and
  /// show, or the reader would lose them on the next open.
  static func shownSecond(below floor: Int64) -> Int64 { floor == .min ? floor : floor - 1 }

  /// The oldest second whose stored posts show now; `nil`: every one.
  public var shownFrom: Int64? { floor.map(Self.shownSecond) }

  /// Whether a post of this time shows now.
  public func shows(_ time: Int64) -> Bool { shownFrom.map { time >= $0 } ?? true }

  /// The stretches between shown posts whose posts may be missing: the holes of the coverage from the newest post shown
  /// below the floor's cut second (a newest page cut short above older shown posts), else from the floor or the oldest
  /// post shown, whichever is newer, up to the top of the coverage. Above the top nothing is proven; below the floor
  /// the older pages load the rest. `shown`: the times of the posts the list holds.
  public func holes(shown: [Int64]) -> [ClosedRange<Int64>] {
    guard let top = covered.last?.upperBound, let floor, let from = shownFrom, let oldest = shown.min() else {
      return []
    }
    let low: Int64
    if let below = shown.filter({ $0 < from }).max() {
      low = below + 1
    } else {
      low = max(floor, oldest)
    }
    guard low <= top else { return [] }
    return GapReport.subtract(covered, from: low...top)
  }

  /// The end row: loading while a load it stands for runs (`loading`), else the last load's failure, else "No older
  /// posts found" once the coverage reaches the query's floor and the last load it stands for ended complete
  /// (`complete`: one relay's empty answer claims the whole window while another's was cut short), else "Load older
  /// posts".
  public func end(loading: Bool, failure: String?, complete: Bool) -> TimelineEnd {
    if loading { return .loading }
    if let failure { return .failed(failure) }
    if complete, let floor, floor <= ProfileCoverage.queryFloor { return .exhausted }
    return .more
  }

  /// The oldest second a profile's queries page.
  public static let queryFloor: Int64 = 0

  /// The relays that stopped before they answered a query. One cut by its page count did answer.
  public static func unanswered(_ end: QueryEnd) -> Set<RelayURL> {
    guard case .partial(let reasons) = end else { return [] }
    return Set(
      reasons.compactMap { reason in
        guard case .stopped(let relay, let stop) = reason, stop != .stalled(.pageBudget) else { return nil }
        return relay
      })
  }

  /// Why a query of the author's posts failed, for the end row; `nil` when it did not:
  /// it ended complete, or brought coverage (`grew`) though partial. Without a network path it failed whatever it
  /// brought, since it asked nothing.
  public static func failure(_ end: QueryEnd, grew: Bool) -> String? {
    guard case .partial(let reasons) = end else { return nil }
    if reasons.contains(.paused(.networkPathDown)) { return String(localized: "No connection") }
    guard !grew else { return nil }
    if reasons.contains(.noRelay) { return String(localized: "No relay to ask") }
    let stopped = reasons.contains {
      switch $0 {
      case .stopped, .paused: true
      default: false
      }
    }
    return stopped ? noAnswer : nil
  }

  public static let noAnswer = String(localized: "No relay answered")
}
