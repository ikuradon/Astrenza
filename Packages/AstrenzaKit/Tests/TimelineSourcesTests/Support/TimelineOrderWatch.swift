import Testing
import TimelineRows

@testable import TimelineSources

/// Checks after every tick of a home source that its rows are in timeline order: every row sorts after the one above
/// it (`HomeTimelineSource.sortKey`; the row that closes the window has no key). A row whose key changed while it stood
/// where it was leaves the rows out of order even when no batch moved it, and every insert after that binary-searches
/// unordered rows. The first problem is recorded as an issue unless the test expects one (a mutant's run).
@MainActor
final class TimelineOrderWatch {
  private(set) var problems: [String] = []
  private let recordsIssues: Bool

  init(_ source: HomeTimelineSource, recordsIssues: Bool = true) {
    self.recordsIssues = recordsIssues
    // The source keeps the watch through this closure; the watch does not keep the source.
    source.tickEnded = { [weak source] in
      guard let source, let problem = Self.problem(source) else { return }
      if self.problems.isEmpty, recordsIssues { Issue.record("after the tick at \(source.currentTime): \(problem)") }
      self.problems.append("after the tick at \(source.currentTime): \(problem)")
    }
  }

  /// The first row that does not sort after the row with a key above it, or `nil` when the rows are in order.
  static func problem(_ source: HomeTimelineSource) -> String? {
    var previous: (index: Int, key: HomeRowKey)?
    for (index, id) in source.rowIDs.enumerated() {
      guard let key = source.sortKey(id) else { continue }
      if let previous, !(previous.key < key) {
        return "row \(index) (\(label(id, source))) sorts at or above row \(previous.index) "
          + "(\(label(source.rowIDs[previous.index], source)))"
      }
      previous = (index, key)
    }
    return nil
  }

  private static func label(_ id: TimelineRowID, _ source: HomeTimelineSource) -> String {
    if id == HomeTimelineSource.scanRowID { return "scan" }
    if let lower = HomeGap.lowerBound(of: id) { return "gap \(lower)" }
    return source.order(id).map { "post \($0.createdAt)" } ?? id.rawValue
  }
}
