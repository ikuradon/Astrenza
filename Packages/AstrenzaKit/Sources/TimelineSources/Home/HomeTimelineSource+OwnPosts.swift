import HomeTimeline
import NostrKit
import SyncCore

/// Where a timeline with posts of its own parts the gaps around the place it opened at (`HomeTimelineSource.parted`).
struct HomeGapParting {
  /// The second of the post it opened at; `nil`: it was never there before.
  var place: Int64?
  /// The second the upper part starts at, once a gap was parted: its row keeps its name.
  var start: Int64?
  /// The gaps that relays reached in this run have to send (`SyncState.reachedGaps`); `nil`: all of them.
  var reached: [ClosedRange<Int64>]?
}

/// A list with posts of its own (docs/spec.md, "Timelines"). Its people may be Home's too, and the store then holds
/// their posts where it holds nobody else's.
extension HomeTimelineSource {
  /// The oldest second it shows. It is kept with the place: the sync says what is missing above it when the list opens
  /// again, however many people or relays there are by then.
  var shownDownTo: Int64? { subject == nil ? nil : end?.floor }

  /// The list opens where it was left.
  func partGaps(at place: HomeOrder?) {
    guard subject != nil, let place else { return }
    parting.place = place.createdAt
    report(narrow?.gaps ?? reportedGaps)
  }

  /// A gap around the place the list opened at has its row right above that post, for the part from there up. At the
  /// oldest end, where a gap has it, a reader who goes on upwards would never learn that somebody's posts are missing.
  /// The part below keeps its place. Where the relays reached have less to send, the row stands where theirs begins; for
  /// relays not reached there is none, or it would stand beside the post being read at every opening and load nothing.
  func parted(_ gaps: [ClosedRange<Int64>]) -> [ClosedRange<Int64>] {
    guard let place = parting.place, parting.reached?.isEmpty != true else { return gaps }
    let start = parting.start ?? partStart(above: place)
    let first = parting.reached.map { $0.first { $0.upperBound >= start }?.lowerBound } ?? start
    guard let second = first.map({ max($0, start) }) else { return gaps }
    return gaps.flatMap { gap in
      guard gap.lowerBound <= place, second <= gap.upperBound else { return [gap] }
      if second == start { parting.start = start }
      return [gap.lowerBound...(second - 1), second...gap.upperBound]
    }
  }

  /// The state of a row whose posts nobody can send now, by how many of the sync's authors those are of: where
  /// anybody may have written them, the sync's authors are relays, not people.
  func unreachable(_ authors: Int) -> HomeGap.Load {
    subject?.asked == nil ? .unreachable(authors) : .relaysUnreachable(authors)
  }

  /// Relays may be reached only once the reader went on upwards: the row then stands right above the screen, where it
  /// goes in at once, and not among the rows on it, where it would wait until the reader has passed it (R11).
  private func partStart(above place: Int64) -> Int64 {
    var last = place
    if pendingRestore == nil, let hold = growthHold {
      let first = rows.first { $0.content.isPost && hold.isOnScreen(.row($0.id)) }
      last = max(place, first.flatMap { order($0.id)?.createdAt } ?? place)
    }
    // Whoever wrote the post chose its date, and it can be the last second there is.
    return last == .max ? .max : last + 1
  }
}
