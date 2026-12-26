import UIKit

@testable import Astrenza
@testable import TimelineSources

extension ContainerSimulation {
  /// What a running pull adds to the list's inset: the space above the first row in which the planet turns.
  var band: CGFloat { collectionView.adjustedContentInset.top - controller.barInsets.top }

  /// A finger draws the list at its top down past the threshold and is lifted: the refresh starts, and the list has yet
  /// to bounce back to the band.
  func pull() {
    momentum.isTracking = true
    for _ in 0..<9 { step(scroll: -10) }
    momentum.isTracking = false
    momentum.isDecelerating = true
    controller.pull?.lifted()
  }

  /// The end of a refresh that ended at the list's top, frame by frame, as traced in the app: the band's inset is
  /// already gone, and UIKit animates the offset from where it was at the end to the content's top over `frames`
  /// frames (about 0.3 s), easing in and out, each frame's offset rounded to the pixel and set from those two ends, so
  /// a compensation a batch made in between is undone in the next frame and the anchor check sees the post move. With
  /// the last frame UIKit reports the animation's end (`scrollViewDidEndScrollingAnimation`). The last `framesAtTop`
  /// frames are at the top already (1 as traced; more when the rounding reaches the top before the animation's end,
  /// whose frames then set the top again). `each(frame)` runs at the start of frame `frame` (from 1). No frame before
  /// the last may apply a batch that inserts or removes rows or changes a height (`changedWhileBandCloses`). Without
  /// `reportsEnd`, UIKit reports no end (the app sent to the background or the list taken out of its window during the
  /// return).
  func closeRefreshBand(
    frames: Int = 18, framesAtTop: Int = 1, reportsEnd: Bool = true, each: (Int) -> Void = { _ in }
  ) {
    let start = collectionView.contentOffset.y
    let top = -collectionView.adjustedContentInset.top
    let scale = window.screen.scale
    var previous = start
    for frame in 1...frames {
      let progress = Double(frame) / Double(frames - framesAtTop + 1)
      let eased = CGFloat((1 - cos(Double.pi * min(1, progress))) / 2)
      let target = progress >= 1 ? top : ((start + (top - start) * eased) * scale).rounded() / scale
      let (collectionView, controller) = (collectionView, controller)
      step(
        scroll: target - previous, before: { each(frame) },
        afterScroll: {
          collectionView.contentOffset.y = target
          if frame == frames && reportsEnd { controller.scrollViewDidEndScrollingAnimation(collectionView) }
        })
      previous = target
      guard frame < frames else { continue }
      let changed = frameBatches.filter {
        !$0.insertedIDs.isEmpty || !$0.removedIDs.isEmpty || !$0.heightChanges.isEmpty
      }
      guard !changed.isEmpty else { continue }
      let detail = changed.map { "+\($0.insertedIDs.count) -\($0.removedIDs.count) ~\($0.heightChanges.count)" }
      record(.changedWhileBandCloses, detail.joined(separator: ", ") + "; \(state())")
    }
  }

  /// The bounce after a pull's lift as UIKit runs it, frame by frame: the list decelerates towards the content's top
  /// (a pull's band included while it refreshes, read every frame, since the refresh can end meanwhile)
  /// in steps of at most `step` points, then stops there and reports the deceleration's end
  /// (`scrollViewDidEndDecelerating`), with no scroll animation. `each(frame)` runs at the start of frame `frame`
  /// (from 1). The frame after it is the first one at rest.
  func bounceToTop(step: CGFloat = 10, each: (Int) -> Void = { _ in }) {
    momentum.isTracking = false
    momentum.isDecelerating = true
    var frame = 0
    while collectionView.contentOffset.y < -collectionView.adjustedContentInset.top, frame < 100 {
      frame += 1
      let current = frame
      let rest = -collectionView.adjustedContentInset.top
      self.step(scroll: min(step, rest - collectionView.contentOffset.y), before: { each(current) })
    }
    momentum.isDecelerating = false
    controller.scrollViewDidEndDecelerating(collectionView)
  }
}
