import NostrKit
import RelayCore

// What a query range's end records (decision 0002, "Query layer": "What a range claims", "A lookup records nothing").
extension SyncMachine {
  /// Whether a query records its shape and claims (`QuerySpec.recordsCoverage`).
  func recordsCoverage(_ spec: QuerySpec) -> Bool {
    spec.recordsCoverage || queryMutant == .lookupRecords
  }

  /// Records what the range's end may claim; the reason it leaves the query partial, if any.
  mutating func claimQueryRange(_ range: QueryRange, _ how: RangeEnd, _ output: inout [SyncCommand])
    -> QueryPartialReason?
  {
    let whole = CoverageInterval(
      relay: range.relay, shape: range.pager.filter.shape, since: range.since, until: range.until)
    var claim = CoverageRecorder.claim(how, keepsTopWhenInterrupted: true)
    guard range.plan.recordsCoverage else {
      switch claim {
      // Nothing to cut, but the caller must not take what the store holds for all the relay sent.
      case .whole: return range.unstored.isEmpty ? nil : .unstored(range.relay)
      case .fetchedTops(let stop), .nothing(let stop): return .stopped(range.relay, stop)
      }
    }
    switch (queryMutant, claim) {
    case (.deadlineClaimsWhole, .fetchedTops(.timeLimit)), (.cutRangeClaimsWhole, .fetchedTops): claim = .whole(whole)
    default: break
    }
    func record(_ interval: CoverageInterval) -> CoverageInterval? {
      recorder.recordPaged(
        interval, sent: range.pager.filter.shape, unstoredNewest: range.unstoredNewest, unstored: range.unstored,
        &output)
    }
    switch claim {
    case .whole(let interval):
      let kept = record(interval)
      return kept?.since == interval.since ? nil : .unstored(range.relay)
    case .fetchedTops(let stop):
      let tops = CoverageRecorder.fetchedTops(
        relay: range.relay, pager: range.pager, since: range.since, until: range.until,
        passesFullSeconds: range.plan.passesFullSeconds)
      for top in tops {
        guard queryMutant == .cutRangeDropsTags else {
          _ = record(top)
          continue
        }
        let untagged = Filter(authors: top.shape.authors, kinds: top.shape.kinds).shape
        _ = record(CoverageInterval(relay: top.relay, shape: untagged, since: top.since, until: top.until))
      }
      return .stopped(range.relay, stop)
    case .nothing(let stop): return .stopped(range.relay, stop)
    }
  }
}
