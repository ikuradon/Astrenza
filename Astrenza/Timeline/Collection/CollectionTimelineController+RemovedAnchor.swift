import TimelineSources
import TimelineSpikeKit
import UIKit

/// Decision 0002, "Removed anchor": the row that takes the place of an anchored row a batch removes.
extension CollectionTimelineController {
  /// The compensation reference, or when this batch removes it (owner decision, decision 0002 "Removed anchor") the row
  /// that takes its place, so a post stays on screen wherever one is left:
  /// - When no post is left below the removed row and the nearest surviving post above would end at or above the ruler
  ///   where the rows stand after the removal (with no row between them: the removed row's top is at or above the
  ///   ruler), that post takes the ruler and the rows below follow it; with no post above, the first row left below
  ///   does when the removed row's top is at or above the ruler. Rows that are no post (a closed window's gap row, a
  ///   profile's end row, a gap row between) would show a sliver of themselves and no post. With no row left below,
  ///   this applies when rows that are no post (a gap row) stand between the removed row and the post above.
  /// - Else the next surviving row below takes the removed row's top, unless every row left from it to the end would
  ///   end at or above the ruler there: then the nearest surviving post above takes the ruler, or with none the first
  ///   of those rows. When the rows left would reach below the ruler but none of the posts left would (only rows that
  ///   are no post, a closing row, would show), the post left nearest the ruler takes it and the rows below follow.
  /// - With no surviving row below, the nearest surviving row above takes the removed row's top, or, when it would end
  ///   at or above the ruler there, the ruler.
  /// "At or above" allows the picker's tolerance (`ProbeViewport.visibilityTolerance`): content coordinates carry float
  /// noise, and a row that ends that close below the ruler is not visible. The end space fills what is below. A removed
  /// restored row ends the restored reference. The `survivorStays` mutant keeps the survivor where it was; the
  /// `closingRowInBand`, `closingRowAboveScreen`, `postBelowAboveScreen` and `survivorAboveScreen` mutants leave a row
  /// that is no post, or one ending above the ruler, at the removed row's top.
  func referenceSurviving(_ removed: [TimelineRowID]) -> Reference? {
    let reference = compensationReference()
    if let restored = restoredReference, removed.contains(restored.id) { restoredReferenceEnded("removed") }
    guard let reference else { return nil }
    guard !removed.isEmpty, removed.contains(reference.id), let index = indexByID[reference.id] else {
      return reference
    }
    let removedSet = Set(removed)
    let rows = 0..<min(ids.count, layout.count)
    let left = rows.filter { $0 > index && !removedSet.contains(ids[$0]) }
    if mutant == .survivorStays {
      return left.first.map { Reference(id: ids[$0], offset: layout.top(of: $0) - rulerY) }
    }
    let above = rows.last { $0 < index && !removedSet.contains(ids[$0]) }
    let post = rows.last { $0 < index && !removedSet.contains(ids[$0]) && isPost($0) }
    let offset = reference.offset
    let tolerance = CGFloat(ProbeViewport.visibilityTolerance)
    if !left.contains(where: isPost), mutant != .closingRowInBand, mutant != .closingRowAboveScreen,
      let taking = referenceWithNoPostLeft(left, post: post, removedAt: index, offset: offset, removedSet)
    {
      return taking
    }
    if let first = left.first {
      let leftHeight = left.reduce(CGFloat(0)) { $0 + layout.heights[$1] }
      if offset + leftHeight <= tolerance, mutant != .closingRowAboveScreen {
        return Reference(id: ids[post ?? first], offset: 0)
      }
      if mutant != .postBelowAboveScreen, let nearest = postLeftNearestRuler(left, offset: offset) {
        return Reference(id: ids[nearest], offset: 0)
      }
      return Reference(id: ids[first], offset: offset)
    }
    guard let above else { return nil }
    let endsAboveRuler = offset + layout.heights[above] <= tolerance
    return Reference(id: ids[above], offset: endsAboveRuler && mutant != .survivorAboveScreen ? 0 : offset)
  }

  /// `referenceSurviving` with no post `left` below the anchored row removed at `index` and `offset`: the nearest post
  /// above (`post`) at the ruler when it would end at or above the ruler where the rows stand after the removal (the
  /// rows between it and the removed row stay above the rows left below, or with none left the nearest of them takes
  /// the removed row's top); with no post above, the first row left at the ruler when the removed row's top is at or
  /// above it. `nil`: the usual placement keeps a post on screen, or none is left.
  private func referenceWithNoPostLeft(
    _ left: [Int], post: Int?, removedAt index: Int, offset: CGFloat, _ removedSet: Set<TimelineRowID>
  ) -> Reference? {
    let tolerance = CGFloat(ProbeViewport.visibilityTolerance)
    guard let post else {
      return left.first.flatMap { offset <= tolerance ? Reference(id: ids[$0], offset: 0) : nil }
    }
    let between = (post + 1..<index).filter { !removedSet.contains(ids[$0]) }
    guard !left.isEmpty || !between.isEmpty else { return nil }
    let staying = left.isEmpty ? between.dropLast() : between[...]
    let postEnd = offset - staying.reduce(CGFloat(0)) { $0 + layout.heights[$1] }
    return postEnd <= tolerance ? Reference(id: ids[post], offset: 0) : nil
  }

  /// The last of the posts `left` below a row removed at `offset` that ends at or above the ruler when they stand from
  /// the removed row's top, or `nil` when one of them reaches below it (it stays on screen as it is) or none is left.
  private func postLeftNearestRuler(_ left: [Int], offset: CGFloat) -> Int? {
    let tolerance = CGFloat(ProbeViewport.visibilityTolerance)
    var end = offset
    var nearest: Int?
    for row in left {
      end += layout.heights[row]
      guard isPost(row) else { continue }
      if end > tolerance { return nil }
      nearest = row
    }
    return nearest
  }

  /// Row `index` is a post someone reads, not a row the list adds around the posts.
  private func isPost(_ index: Int) -> Bool { source.row(ids[index])?.content.isPost == true }
}
