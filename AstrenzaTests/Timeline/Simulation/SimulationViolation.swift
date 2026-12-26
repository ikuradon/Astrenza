/// A broken rule in one simulated frame.
struct SimulationViolation: CustomStringConvertible, Hashable, Sendable {
  enum Kind: String, Sendable {
    /// The row the container keeps ended a frame more than 1 pt from its expected position.
    case anchorMoved
    /// A frame had no row to keep (no reference), or the row kept is gone from the list.
    case anchorLost
    /// A cell on screen is not at its row's layout frame (stale attributes in UIKit).
    case cellOffLayout
    /// A measured row's laid-out height changed while the list decelerated.
    case heightChangedWhileDecelerating
    /// Rows were inserted or removed (top insert, gap load) while the list decelerated.
    case structureChangedWhileDecelerating
    /// Held growth was not applied in one batch at the end of the momentum.
    case releaseNotOneBatch
    /// The restored row did not land at its saved offset.
    case restoreMissed
    /// The simulation could not set up a scripted workload (no target row): the run proves nothing.
    case workloadMissing
    /// A late insert or removal (rule R11) applied while its position was on screen, in a frame without a user
    /// action (a tap on the pill or pull-to-refresh).
    case lateChangeOnScreen
    /// A late change of the scenario's late exercise did not end as rule R11 requires: one off screen did not
    /// apply in the frame it arrived, or one on screen did not wait to the end of its phase.
    case lateChangeMisjudged
    /// A measured row's laid-out height changed in a frame whose batches announced no height change for it (a
    /// resolve that broke the layout policy, corrected later; the home workload checks it).
    case undeclaredHeightChange
    /// The unread count or "N new" broke the count rules (UX-2): more new than unread posts, or a post at or below the
    /// reading position still unread (the home workload checks it).
    case unreadMiscounted
    /// The unread badge's tap did not show the newest post at the top, with nothing unread (the home workload).
    case jumpMissed
    /// A gap row is not where its range puts it (UX-3): a post above it older than its range, or one below it within
    /// or newer than its range (the home workload).
    case gapMisplaced
    /// A gap row's load did not go as UX-3 and the half-screen rule require: a tap started none or loaded the other
    /// end, it stayed loading or ended neither gone nor tappable again, or the batch that applied an older end named
    /// the newer end (the home workload).
    case gapLoadMissed
    /// A resolver job that waits for the list's rest started during a drag or a momentum (`ResolveJob.waitsForRest`; the
    /// home workload).
    case resolvedWhileMoving
    /// The automatic backfill started loading a gap row the list showed on screen (decision 0002, "Backfill after an
    /// absence": rows on screen are left to the user; the home workload).
    case gapBackfilledOnScreen
    /// A batch inserted or removed rows or changed a row's height while the band of a refresh control ended at the
    /// list's top closed, before the list rested at its top (`ContainerSimulation.closeRefreshBand`).
    case changedWhileBandCloses
    /// A judged frame ended with the offset past the end of the content the layout reports (decision 0002, "End of a
    /// list"). UIKit clamps it at a layout pass of its own, which the simulation does not always reach (a removal's
    /// batch alone leaves it), and every row on screen then moves down: the end space must cover it in the change's
    /// update.
    case offsetPastEnd
    /// The scan row broke the window's rules (decision 0005, "The window's shape"; the home workload): its count is not
    /// the span's stored posts, a post inside the span got a row, a tap loaded another end than the row's place names
    /// (`LoadEnd.at`), or a read's posts landed on the other side of the row.
    case scanMissed
  }

  let frame: Int
  let phase: String
  let kind: Kind
  let detail: String

  var description: String { "frame \(frame) [\(phase)] \(kind.rawValue): \(detail)" }
}
