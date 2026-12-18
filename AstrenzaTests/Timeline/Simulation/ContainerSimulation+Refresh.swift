import UIKit

@testable import Astrenza
@testable import TimelineSources

extension ContainerSimulation {
  /// UIKit's end of a refresh control ended at the list's top, frame by frame, as traced in the app: the band's inset
  /// is already gone, and UIKit animates the offset from where it was at the end to the content's top over `frames`
  /// frames (about 0.3 s), easing in and out, each frame's offset rounded to the pixel and set from those two ends, so
  /// a compensation a batch made in between is undone in the next frame and the anchor check sees the post move. With
  /// the last frame UIKit reports the animation's end (`scrollViewDidEndScrollingAnimation`). The last `framesAtTop`
  /// frames are at the top already (1 as traced; more when the rounding reaches the top before the animation's end,
  /// whose frames then set the top again). `each(frame)` runs at the start of frame `frame` (from 1). No frame before
  /// the last may apply a batch that inserts or removes rows or changes a height (`changedWhileBandCloses`).
  func closeRefreshBand(frames: Int = 18, framesAtTop: Int = 1, each: (Int) -> Void = { _ in }) {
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
          if frame == frames { controller.scrollViewDidEndScrollingAnimation(collectionView) }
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
}
