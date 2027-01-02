import Foundation
import HomeTimeline
import NostrKit
import TimelineRows

/// A list that is made anew while the reader is in it, with other entries of the same time or other rows of them
/// (Mentions, `MentionsShown` and `HomeActivityGrouping`): they stay where they were.
extension HomeTimelineSource {
  /// The rows on the screen, from the one the list keeps in place on: where each stands among the others, and where on
  /// the screen.
  private var placesOnScreen: [(place: HomeOrder, offset: CGFloat)] {
    guard let rowPlacement, let first = readingAnchor.flatMap({ index(of: $0.rowID) }) else { return [] }
    var places: [(place: HomeOrder, offset: CGFloat)] = []
    for row in rows[first...] {
      guard let offset = rowPlacement.rulerOffset(of: row.id), rowPlacement.shows(row.id, atRulerOffset: offset) else {
        break
      }
      if let place = EventID(hex: row.id.rawValue).flatMap(materializer.place(ofRow:)) {
        places.append((place, offset))
      }
    }
    return places
  }

  /// The place of the last row on the screen: a list that takes the place of this one has to go down to there. `nil`: it
  /// shows none, and the other opens as it likes.
  public var screenEnd: HomeOrder? { placesOnScreen.last?.place }

  /// Nobody moved it from where it opened.
  private var isAtFirstRow: Bool {
    readingAnchor.map { $0.rowID == rows.first?.id && $0.offset >= -1 } ?? true
  }

  /// Call it after `start(_:context:cut:muted:)`. The first row on the screen that both lists have stays exactly where it
  /// is, or as near as the rows above it reach. Without one, the next older entry takes the place of the first. What is
  /// newer stands above it, unread. A list that is still opening at its newest entry goes on with it here.
  public func takePlace(of shown: HomeTimelineSource) {
    // Before the first window, or its pictures would load by the wrong rule.
    resolverState.network = shown.resolverState.network
    if let end = shown.profile?.end { setEnd(end) }
    opensAtNewest = shown.opensAtNewest && shown.isAtFirstRow
    let places = shown.placesOnScreen
    guard !opensAtNewest, let first = places.first else { return }
    let rows = materializer.placesOfRows
    func index(of place: HomeOrder) -> Int {
      var (low, high) = (0, rows.count)
      while low < high {
        let middle = (low + high) / 2
        if rows[middle].place < place { low = middle + 1 } else { high = middle }
      }
      return low
    }
    for (place, offset) in places {
      let index = index(of: place)
      guard index < rows.count, rows[index].place == place else { continue }
      requestRestore(TimelineAnchor(rowID: Self.rowID(rows[index].row), offset: offset), holdsPosition: true)
      pendingRestoreMayLackRows = true
      return
    }
    guard let row = rows.isEmpty ? nil : rows[min(index(of: first.place), rows.count - 1)].row else { return }
    requestRestore(TimelineAnchor(rowID: Self.rowID(row), offset: max(first.offset, 0)), holdsPosition: true)
  }

  /// The list opens at its newest entry: what stands in several rows of one post is in one of them from now on
  /// (`HomeActivityGrouping.byPost`).
  public func gatherRows() {
    let update = materializer.gatherRows()
    if !update.isEmpty { pending.append(update) }
  }
}
