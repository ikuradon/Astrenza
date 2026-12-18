import QuartzCore
import TimelineSpikeKit
import UIKit

/// How the lift reached the list (`GestureRecord.panEndedTime`, `GestureRecord.listAtLiftUpdate`): input and
/// UIKit state only, never the anchor or the content. Recorded for drags and flings; no rule reads it.
extension AnchorProbe {
  /// The list's pan recognizer ended (its action ran at `time`): the release velocity, and the first such time.
  func panEnded(velocity: CGFloat, time: Double) {
    guard phase?.gesture != nil else { return }
    phase?.gesture?.liftVelocity = Double(velocity)
    if phase?.gesture?.panEndedTime == nil { phase?.gesture?.panEndedTime = time }
  }

  /// The probe's first callback of the UI update in progress (`updateIndex + 1`, the display link's): whether the
  /// list is decelerating, read before anything else the probe does in the update. A second display-link callback
  /// before that update's commit keeps the first reading.
  func noteFirstCallback() {
    guard phase?.gesture != nil, let list = observedList, phase?.firstCallback?.update != updateIndex + 1 else {
      return
    }
    phase?.firstCallback = (updateIndex + 1, list.isDecelerating)
  }

  /// After the commit of update `updateIndex`: when it is the lift update (the lift was seen in it, before or after
  /// the first callback), the list's state at that callback goes into the gesture record.
  func noteLiftUpdate() {
    guard let gesture = phase?.gesture, gesture.listAtLiftUpdate == nil, gesture.liftFrame == updateIndex,
      let callback = phase?.firstCallback, callback.update == updateIndex
    else { return }
    phase?.gesture?.listAtLiftUpdate = callback.decelerating ? .decelerating : .notYetDecelerating
  }
}
