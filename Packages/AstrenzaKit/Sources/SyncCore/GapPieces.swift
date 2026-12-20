import NostrKit
import RelayCore

/// One missing piece of a range on one relay: the authors missing over every second of it, and only those.
public struct GapPiece: Hashable, Sendable {
  public let relay: RelayURL
  public let authors: [PublicKey]
  public let range: ClosedRange<Int64>

  public init(relay: RelayURL, authors: [PublicKey], range: ClosedRange<Int64>) {
    self.relay = relay
    self.authors = authors
    self.range = range
  }
}

/// The missing pieces of a range (decision 0002, "Gap load"), whatever end of a gap asks for it: per relay, the range
/// cut where the set of authors the relay has not completed changes, each piece naming only the authors missing over
/// all of it. A stretch an author has covered on the relay is never in a piece of that author, so no fill asks it
/// again. It knows nothing of gap rows: a gap's newer end, its older end's slice and the end of the timeline use it alike.
public enum GapPieces {
  public enum Order: Hashable, Sendable {
    case newestFirst
    case oldestFirst
  }

  /// Per relay, the missing pieces of `range` for the relay's authors (in their order) over `coverage`, in `order`.
  /// A relay with nothing missing has none.
  public static func plan(
    range: ClosedRange<Int64>, order: Order, coverage: CoverageSnapshot, relays: [RelayURL: [PublicKey]]
  ) -> [RelayURL: [GapPiece]] {
    var plan: [RelayURL: [GapPiece]] = [:]
    for (relay, authors) in relays {
      let pieces = pieces(of: range, on: relay, authors: authors, coverage: coverage)
      guard !pieces.isEmpty else { continue }
      plan[relay] = order == .oldestFirst ? pieces : pieces.reversed()
    }
    return plan
  }

  /// The relay's pieces, oldest first.
  static func pieces(
    of range: ClosedRange<Int64>, on relay: RelayURL, authors: [PublicKey], coverage: CoverageSnapshot
  ) -> [GapPiece] {
    var missing: [(author: PublicKey, ranges: [ClosedRange<Int64>])] = []
    var seen = Set<PublicKey>()
    for author in authors where seen.insert(author).inserted {
      missing.append((author, GapReport.subtract(coverage.covered(author, on: relay), from: range)))
    }
    return pieces(of: range, on: relay, missing: missing)
  }

  /// The relay's pieces of `range`, oldest first, from each author's missing ranges inside it (sorted, merged; in the
  /// authors' order).
  static func pieces(
    of range: ClosedRange<Int64>, on relay: RelayURL, missing: [(author: PublicKey, ranges: [ClosedRange<Int64>])]
  ) -> [GapPiece] {
    let missing = missing.filter { !$0.ranges.isEmpty }
    // Every second where an author's missing part starts, or starts again after it.
    var cuts = Set<Int64>()
    for entry in missing {
      for part in entry.ranges {
        cuts.insert(part.lowerBound)
        if part.upperBound < range.upperBound { cuts.insert(part.upperBound + 1) }
      }
    }
    let starts = cuts.sorted()
    var pieces: [GapPiece] = []
    for (index, start) in starts.enumerated() {
      let end = index + 1 < starts.count ? starts[index + 1] - 1 : range.upperBound
      let names = missing.filter { entry in entry.ranges.contains { $0.contains(start) } }.map(\.author)
      guard !names.isEmpty else { continue }
      if let last = pieces.last, last.authors == names, last.range.upperBound + 1 == start {
        pieces[pieces.count - 1] = GapPiece(relay: relay, authors: names, range: last.range.lowerBound...end)
      } else {
        pieces.append(GapPiece(relay: relay, authors: names, range: start...end))
      }
    }
    return pieces
  }
}
