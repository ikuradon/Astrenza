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

/// A broken rule of the gap fill a test switches on (`SyncMachine.fillMutant`): pieces, their queue, their budget and
/// what a fill reads (decision 0002, "Gap load"). Each must make a test fail. Stored in debug builds only; nothing sets
/// one outside tests.
enum GapFillMutant: Hashable, Sendable, CaseIterable {
  /// A gap fill's piece names every author missing anywhere on its relay, not only those missing over all of it, and its
  /// range sends them as planned (the check at each request would drop them again): it asks (and claims) stretches
  /// some of them already covered.
  case pieceClaimsAllAuthors
  /// Each piece of a fill on a relay gets a page count and a time of its own, and a piece cut by its budget does not
  /// stop the next.
  case pieceBudgetPerPiece
  /// A gap fill reads the coverage asked for, confirmed or not.
  case fillOverAskedCoverage
  /// An older-end fill asks the whole range, not its slice.
  case olderAsksAboveSlice
  /// A fill's range pager starts every planned piece at once.
  case piecesInParallelPerRelay
  /// The pieces waiting in a fill's queue do not keep a one-slot relay's live stream from going out between two.
  case queueBouncesStream
  /// A running fill's range sends its next planner part, next page or confirmation as planned, without asking the
  /// fill's coverage now which of its authors are still missing.
  case partsNotRechecked
  /// The check at each request also narrows the two that ask only whether the page before was cut, so an empty answer
  /// for the authors left completes a part a dropped author's posts cut.
  case confirmationsNarrowed
}
