/// A broken coverage rule a test switches on (`SyncMachine.coverageMutant`): every claim the rules forbid keeps a
/// mutant that must make a test fail (decision 0005, section 2). The switch is stored in debug builds only;
/// nothing sets one outside tests.
enum CoverageMutant: Hashable, Sendable, CaseIterable {
  /// A withdrawal records its range instead of cutting it.
  case withdrawAdds
  /// A query page that reached its EOSE idle timeout counts as answered with EOSE.
  case timedOutPageAnswered
  /// A query page the relay closed (CLOSED) counts as answered with EOSE.
  case closedPageAnswered
  /// A query range out of time claims all of its range.
  case deadlineClaimsWhole
  /// Events the store did not write do not cut a claim.
  case unstoredIgnored
  /// Retention runs while query ranges page, and query ranges start while it waits or runs.
  case retentionIgnoresQueries
  /// A query range cut short (out of pages or time, a saturated second, an interruption) claims all of its range.
  case cutRangeClaimsWhole
  /// A query range cut short records the tops its pages fetched under their authors and kinds alone, without the tags.
  case cutRangeDropsTags
  /// A query page with fewer events than the page limit completes its range.
  case shortPageCompletes
  /// A query range is planned without the relay's `max_limit` and ignores limits that change under it.
  case pageLimitOverMaxLimit
  /// A search is paged as its other fields and records their shape.
  case searchRecorded
  /// A query that records no coverage (a lookup of replaceable events) is planned over the coverage and records its
  /// shape and claims.
  case lookupRecords
}
