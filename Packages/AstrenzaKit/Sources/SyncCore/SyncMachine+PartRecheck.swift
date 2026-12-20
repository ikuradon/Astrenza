import NostrKit
import RelayCore

extension SyncMachine {
  /// What a fill's range sends for a request its pager made.
  enum PageRecheck {
    /// The request, for the authors still missing.
    case send(Filter)
    /// No author of the part is missing any more: the part ends without the request, and this is what its end starts.
    case skipped([RangePager.Command])
  }

  /// A fill's range asks its relay again, before every request it sends (a planner part's first page, a next page, a
  /// confirmation), which of the part's authors the fill's coverage still misses (decision 0002, "Gap load"), as the
  /// queue cuts a waiting piece again (`recut`): a resume, another fill or a live stream may have covered some since
  /// the piece was cut. The stretch asked about is what the part's pages have not proved yet, from the range's lower
  /// end up to the part's proven bound (`CoverageRecorder.provenBound`); an author whose coverage holds it is dropped,
  /// keeping what the part's pages proved for it, and a part with no author left is skipped: its request is not sent
  /// and does not count against the fill's pages on the relay, and the next part starts with what is left of them.
  /// Not a narrower stretch: the pager pages down from its cursor, so only its authors can narrow. A confirmation (the
  /// request below a page's oldest second, or one older event below the range) is never narrowed: its empty answer
  /// completes the part, which proves the page whole only for the authors the page named, and a dropped author's posts
  /// may be what cut it. It names the page's authors, or is skipped when none of them is missing.
  mutating func recheck(_ id: Int, piece: Int, _ filter: Filter) -> PageRecheck {
    guard let range = ranges[id], range.purpose == .gap, let queueID = range.queue,
      let queue = fillQueues[queueID], range.pager.pieces.indices.contains(piece)
    else { return .send(filter) }
    #if DEBUG
      if fillMutant == .partsNotRechecked || fillMutant == .pieceClaimsAllAuthors { return .send(filter) }
    #endif
    let bound = CoverageRecorder.provenBound(of: range.pager.pieces[piece], since: range.since)
    let top = min(range.until, (bound ?? range.until + 1) - 1)
    let asked = filter.authors ?? []
    guard top >= range.since, !asked.isEmpty else { return .send(filter) }
    let still = missing(asked, in: range.since...top, on: range.relay, over: queue)
      .filter { !$0.ranges.isEmpty }.map(\.author)
    guard still.count < asked.count else { return .send(filter) }
    if range.pager.pieces[piece].confirming, !still.isEmpty, !narrowsConfirmations { return .send(filter) }
    let kept = Set(still)
    for author in asked where !kept.contains(author) {
      if let bound {
        ranges[id]?.dropped.tops[author] = max(range.dropped.tops[author] ?? bound, bound)
      } else {
        ranges[id]?.dropped.unproven.insert(author)
      }
    }
    guard !still.isEmpty else { return .skipped(ranges[id]?.pager.skip(piece) ?? []) }
    ranges[id]?.pager.narrow(piece, to: still)
    var narrowed = filter
    narrowed.authors = still
    return .send(narrowed)
  }

  private var narrowsConfirmations: Bool {
    #if DEBUG
      fillMutant == .confirmationsNarrowed
    #else
      false
    #endif
  }
}

/// Authors a fill's range stopped asking because the fill's coverage holds them by now (`SyncMachine.recheck`): they
/// claim only what the pages that named them proved, whatever the range's end.
struct DroppedAuthors: Hashable, Sendable {
  /// The lowest second down to which those pages proved the range for each.
  var tops: [PublicKey: Int64] = [:]
  /// Those no page that ended with EOSE proved anything of.
  var unproven: Set<PublicKey> = []

  var isEmpty: Bool { tops.isEmpty && unproven.isEmpty }
}
