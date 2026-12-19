import Observation
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// The restore the container must hold, followed from the restore requests and the user's actions, never from the
/// container's own state. A request's life ends in one of three ways: it lands (the source is told it is done,
/// `didRestore()`, which every landing path of the container calls once the row is in place: a batch that brings the
/// row, a layout pass, the request's observation, a direct call), it is replaced by another request, or the source
/// drops it (also `didRestore()`). The container acknowledges a request only once it placed the row, which needs the
/// row in its list and in the source (`applyPendingRestore`'s guard); a source drops one whose row it no longer has
/// (the home source's `retargetGoneRestore`, which runs before the list receives the batch that removes the row, so
/// the list still has it then). So a request whose life ends without a request after it landed only when both had its
/// row; never when the source drops it or moves it to another row. Only a landing places a row. A landed relaunch
/// restore holds its row until the first touch, any scroll that reaches the list's delegate other than the container's
/// own adjustments (the user's, a direct write, UIKit's clamp), a batch's scroll request once the batch measured its
/// rows, or a batch that removes the row (`restoredReferenceEnded`); a jump holds nothing and ends an earlier hold.
/// Phases do not end it.
@MainActor
final class RestoreHold {
  /// A change of the request, read just before it: the request whose life ends there (`nil` when none was pending).
  private struct Change {
    let ending: TimelineAnchor?
    let holds: Bool
    /// Its row was in the list and in the source then, as the container's landing needs: only such a request can have
    /// landed.
    let placeable: Bool
  }

  /// The row the container keeps while the restore holds.
  private(set) var row: TimelineRowID?
  /// Called when a request lands (with its anchor) or the hold ends (with `nil`).
  var changed: ((_ landed: TimelineAnchor?) -> Void)?
  /// The list the container shows: a request whose row is not in it cannot land.
  weak var controller: CollectionTimelineController?
  private let source: any TimelineSource
  /// The request's changes since the last `resolve()`, in order.
  private var changes: [Change] = []

  init(source: any TimelineSource) {
    self.source = source
    observe()
  }

  /// Settles the requests whose life ended since the last call: one landed when the value after it is `nil` (read
  /// from the next change, or from the source after the last one), so no request replaced it, and its row was in the
  /// list and in the source (`Change.placeable`). Called before every change the check follows, so a landing takes
  /// its place before the next measurement or move.
  func resolve() {
    guard !changes.isEmpty else { return }
    let seen = changes
    changes = []
    for (index, change) in seen.enumerated() {
      let after = index + 1 < seen.count ? seen[index + 1].ending : source.pendingRestore
      guard let request = change.ending, after == nil, change.placeable else { continue }
      row = change.holds ? request.rowID : nil
      changed?(request)
    }
  }

  /// A touch, or a scroll that reaches the list's delegate, ends the hold. `resolvingFirst`: requests that ended before
  /// it settle first (false only where a landing may follow the end in the same batch).
  func end(resolvingFirst: Bool = true) {
    if resolvingFirst { resolve() }
    guard row != nil else { return }
    row = nil
    changed?(nil)
  }

  /// The container's own rule put another row at the ruler in place of the held one (decision 0002, "End of a list": no
  /// placement without a post on screen): that row is held now.
  func moved(to id: TimelineRowID) {
    if row != nil { row = id }
  }

  /// A batch that removes the held row ends the hold (after the batch took its reference).
  func end(removing removed: [TimelineRowID]) {
    resolve()
    if let row, removed.contains(row) { end() }
  }

  /// The container can place row `id`: it is in the list and the source still has it.
  private func placeable(_ id: TimelineRowID) -> Bool {
    controller?.indexByID[id] != nil && source.row(id) != nil
  }

  /// Reads the request each time it changes. The observation calls back before the value changes, so the request read
  /// there is the one whose life ends; how it ended is settled in `resolve()`, once the new value is known.
  private func observe() {
    withObservationTracking {
      _ = source.pendingRestore
    } onChange: { [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        let request = self.source.pendingRestore
        self.changes.append(
          Change(
            ending: request, holds: self.source.pendingRestoreHolds,
            placeable: request.map { self.placeable($0.rowID) } ?? false))
        self.observe()
      }
    }
  }
}
