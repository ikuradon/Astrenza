import QuartzCore
import TimelineSpikeKit
import UIKit

/// Fault injection: the probe must flag an anchor shift that the harness makes on purpose.
extension TimelineSpikeHarness {
  /// Shifts the list's scroll view content (its layer's sublayer transform) for one commit, for the rest
  /// of the seed, or (coverage) in a commit outside the UI update cycle. The probe must see it through
  /// the marker presentation geometry.
  func injectFault(_ fault: SpikeFault) {
    guard let window = probe.window, let viewport,
      let scrollView = ProbeGeometry.listScrollView(in: window, viewport: viewport)
    else {
      report.notes.append("fault injection: no list scroll view found")
      return
    }
    let layer = scrollView.layer
    let original = layer.sublayerTransform
    let shifted = CATransform3DTranslate(original, 0, CGFloat(fault.points), 0)
    faultInjected = true
    let reset = { layer.sublayerTransform = original }
    switch fault.kind {
    case .transient:
      layer.sublayerTransform = shifted
      probe.faultArmed = true
      probe.afterNextSample = reset
    case .permanent:
      layer.sublayerTransform = shifted
      probe.faultArmed = true
      if faultReset == nil { faultReset = reset }
    case .coverage:
      // After this update's sample: shift and commit outside the update cycle; undo in the next update.
      probe.afterNextSample = { [weak self] in
        DispatchQueue.main.async {
          layer.sublayerTransform = shifted
          self?.probe.faultArmed = true
          CATransaction.flush()
          self?.pendingFrameAction = reset
        }
      }
    }
  }
}
