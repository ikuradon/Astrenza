import Observation
import TimelineSpikeKit

@testable import Astrenza

/// The restore the container must hold, followed from the restore requests and the user's actions, never from the
/// container's own state: a request lands when the source is told it is done (`didRestore()`, which every landing
/// path of the container calls once the row is in place: a batch that brings the row, a layout pass, the request's
/// observation, a direct call) while its row is in the list. A landed relaunch restore holds its row until the first
/// touch or scroll, a batch's scroll request, or a batch that removes the row (`restoredReferenceEnded`); a jump holds
/// nothing and ends an earlier hold. Phases do not end it.
@MainActor
final class RestoreHold {
  /// The row the container keeps while the restore holds.
  private(set) var row: TimelineRowID?
  /// Called when a request lands (with its anchor) or the hold ends (with `nil`).
  var changed: ((_ landed: TimelineAnchor?) -> Void)?
  /// The list the container shows: a request whose row is not in it cannot land.
  weak var controller: CollectionTimelineController?
  private let source: any TimelineSource

  init(source: any TimelineSource) {
    self.source = source
    observe()
  }

  /// The first touch or scroll of the list ends the hold.
  func end() {
    guard row != nil else { return }
    row = nil
    changed?(nil)
  }

  /// A batch's scroll request, or its removal of the held row, ends the hold.
  func end(for batch: TimelineApplyBatch) {
    guard let row else { return }
    if !batch.scrollRequests.isEmpty || batch.removedIDs.contains(row) { end() }
  }

  /// Reads the request each time it changes. The observation calls back before the value changes, so the request
  /// read there is the one ending: done when its row is in the list (a request the source drops or replaces before its
  /// row arrives never lands).
  private func observe() {
    withObservationTracking {
      _ = source.pendingRestore
    } onChange: { [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        if let request = self.source.pendingRestore, self.controller?.indexByID[request.rowID] != nil {
          self.land(request, holds: self.source.pendingRestoreHolds)
        }
        self.observe()
      }
    }
  }

  private func land(_ request: TimelineAnchor, holds: Bool) {
    row = holds ? request.rowID : nil
    changed?(request)
  }
}
