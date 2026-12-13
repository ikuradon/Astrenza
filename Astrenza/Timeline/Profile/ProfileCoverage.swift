import Foundation
import StoreCore
import SyncCore

/// What a profile list shows from the coverage of the author's posts (decision 0002, "Profiles"): the shown floor, the
/// gap rows and the end row's state. Pure: the profile's model reads the coverage (`Sync.queryCoverage`) when the list
/// is built and after each of its queries ended, and hands it here; the profile workload does the same with its own.
struct ProfileCoverage {
  /// The shown floor S: the author's stored posts older than it wait until it falls; `nil` while nothing is covered
  /// (every stored post shows). It is set by the first coverage read and only falls after that: a retention or a
  /// withdrawal that shrinks the coverage never raises it, so no shown post leaves for it and no post that showed
  /// would wait.
  private(set) var floor: Int64?
  /// The covered ranges last read, merged.
  private(set) var covered: [ClosedRange<Int64>] = []
  /// The `profileFloorRises` and `profileNoCutGap` mutants.
  let mutant: HomeTimelineMutant?

  init(mutant: HomeTimelineMutant? = nil) {
    self.mutant = mutant
  }

  /// What a coverage read changed.
  struct Change: Equatable {
    /// The stretch newly proven below the floor, which fell to its lower end: its stored posts show now.
    var proven: ClosedRange<Int64>?
    /// The read covers a second the one before did not.
    var grew = false
  }

  /// Takes the covered ranges read now.
  mutating func take(_ ranges: [ClosedRange<Int64>]) -> Change {
    let before = covered
    covered = ClosedRange.merged(ranges)
    var change = Change()
    change.grew = covered.contains { !GapReport.subtract(before, from: $0).isEmpty }
    guard let lowest = covered.first?.lowerBound else { return change }
    guard let floor else {
      self.floor = lowest
      return change
    }
    if lowest < floor {
      self.floor = lowest
      change.proven = lowest...(floor - 1)
    } else if mutant == .profileFloorRises {
      self.floor = lowest
    }
    return change
  }

  /// Whether a post of this time shows now.
  func shows(_ time: Int64) -> Bool { floor.map { time >= $0 } ?? true }

  /// The gap rows, by range: the holes of the coverage from the newest post shown below the floor (a newest page cut
  /// short above older shown posts), else from the floor or the oldest post shown, whichever is newer, up to the top of
  /// the coverage. Above the top nothing is proven, so no gap row is ever there; below the floor the end row stands for
  /// the rest. `shown`: the times of the posts the list holds.
  func gaps(shown: [Int64]) -> [ClosedRange<Int64>] {
    guard let top = covered.last?.upperBound, let floor, let oldest = shown.min() else { return [] }
    let low: Int64
    if let below = shown.filter({ $0 < floor }).max(), mutant != .profileNoCutGap {
      low = below + 1
    } else {
      low = max(floor, oldest)
    }
    guard low <= top else { return [] }
    return GapReport.subtract(covered, from: low...top)
  }

  /// The end row: loading while a load it stands for runs (`loading`), else the last load's failure, else "No older
  /// posts found" once the coverage reaches the query's floor, else "Load older posts".
  func end(loading: Bool, failure: String?) -> ProfileEnd {
    if loading { return .loading }
    if let failure { return .failed(failure) }
    if let floor, floor <= ProfileCoverage.queryFloor { return .exhausted }
    return .more
  }

  /// The oldest second a profile's queries page.
  static let queryFloor: Int64 = 0

  /// Why a query of the author's posts failed, for the end row or the gap row it ran for; `nil` when it did not:
  /// it ended complete, or brought coverage (`grew`) though partial. Without a network path it failed whatever it
  /// brought, since it asked nothing.
  static func failure(_ end: QueryEnd, grew: Bool) -> String? {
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
    return stopped ? String(localized: "No relay answered") : nil
  }
}
