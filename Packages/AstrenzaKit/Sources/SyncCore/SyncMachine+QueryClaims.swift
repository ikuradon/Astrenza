import NostrKit
import RelayCore

// What a query range's end records (decision 0002, "Query layer": "What a range claims", "A lookup records nothing").
extension SyncMachine {
  /// Whether a query records its shape and claims (`QuerySpec.recordsCoverage`). A search never does: what a relay
  /// finds for some words says nothing about the rest of its other fields' events.
  func recordsCoverage(_ spec: QuerySpec) -> Bool {
    guard spec.search == nil else { return queryMutant == .searchRecorded }
    return spec.recordsCoverage || queryMutant == .lookupRecords
  }

  /// A relay's one answer to a search: its best finds. Older pages would be another list in another order, so an
  /// answer that ended well completes the range. False for a query that is no search.
  mutating func searchAnswered(
    _ range: QueryRange, _ events: [Event], _ outcome: RequestOutcome, _ output: inout [SyncCommand]
  ) -> Bool {
    guard range.plan.filter.search != nil else { return false }
    searchFound(range, events, &output)
    if outcome.allEOSE {
      let whole = CoverageInterval(
        relay: range.relay, shape: range.pager.filter.shape, since: range.since, until: range.until)
      endQueryRange(range.id, .completed(whole), &output)
    } else {
      runQuery(range.id, feeding: .page(piece: 0, events, outcome), &output)
    }
    return true
  }

  /// Reports what a relay found for a search so far, those the store did not write left out.
  func searchFound(_ range: QueryRange, _ events: [Event], _ output: inout [SyncCommand]) {
    let found = events.filter { !range.unstored.contains($0.id) }
    guard range.plan.filter.search != nil, !found.isEmpty else { return }
    output.append(.report(.queryFound(range.query, range.relay, found)))
  }

  /// Records what the range's end may claim; the reason it leaves the query partial, if any.
  mutating func claimQueryRange(_ range: QueryRange, _ how: RangeEnd, _ output: inout [SyncCommand])
    -> QueryPartialReason?
  {
    let whole = CoverageInterval(
      relay: range.relay, shape: range.pager.filter.shape, since: range.since, until: range.until)
    var claim = CoverageRecorder.claim(how, keepsTopWhenInterrupted: true)
    guard range.plan.recordsCoverage else { return reason(of: range, claim) }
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

  /// How a range that records nothing left the query.
  private func reason(of range: QueryRange, _ claim: CoverageRecorder.Claim) -> QueryPartialReason? {
    switch claim {
    // Nothing to cut, but the caller must not take what the store holds for all the relay sent.
    case .whole: range.unstored.isEmpty ? nil : .unstored(range.relay)
    case .fetchedTops(let stop): cutSecond(of: range, stop).map { .cut(range.relay, $0) } ?? .stopped(range.relay, stop)
    case .nothing(let stop): .stopped(range.relay, stop)
    }
  }

  /// The second a range that ran out of pages or time has read down to, itself only in part; `nil` when it read nothing.
  private func cutSecond(of range: QueryRange, _ stop: RangeStop) -> Int64? {
    guard stop == .timeLimit || stop == .stalled(.pageBudget) else { return nil }
    let rest = rest(of: range)
    return rest >= range.since && rest < range.until ? rest : nil
  }

  /// The second from which down a range is still open: its top while it read nothing.
  func rest(of range: QueryRange) -> Int64 {
    let bounds = range.pager.pieces.map { CoverageRecorder.provenBound(of: $0, since: range.since) ?? range.until + 1 }
    return (bounds.max() ?? range.until + 1) - 1
  }
}
