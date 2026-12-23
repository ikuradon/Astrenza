import HomeTimeline

/// A list with posts of its own (docs/spec.md, "Timelines"). Its people may be Home's too, and the store then holds
/// their posts where it holds nobody else's.
extension HomeTimelineSource {
  /// The oldest second it shows. It is kept with the place: the sync says what is missing above it when the list opens
  /// again, however many people or relays there are by then.
  var shownDownTo: Int64? { subject == nil ? nil : end?.floor }

  /// The list opens where it was left.
  func partGaps(at place: HomeOrder?) {
    guard subject != nil, let place else { return }
    partsGapsAt = place.createdAt
    report(narrow?.gaps ?? reportedGaps)
  }

  /// A gap around the place the list opened at has its row right below that post, for the part above it. At the oldest
  /// end, where a gap has it, a reader who goes on upwards from there would never learn that somebody's posts are
  /// missing. The part below keeps its place.
  func parted(_ gaps: [ClosedRange<Int64>]) -> [ClosedRange<Int64>] {
    guard let place = partsGapsAt else { return gaps }
    return gaps.flatMap { gap in
      gap.contains(place) && gap.lowerBound < place
        ? [gap.lowerBound...(place - 1), place...gap.upperBound] : [gap]
    }
  }
}
