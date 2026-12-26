import DebugTimelineWorld
import Foundation
import HomeTimeline
import NostrKit
import ResolverCore

@testable import Astrenza
@testable import TimelineSources

/// The end of the list exercise of the real-data workload (decision 0002, "End of a list"): a home author's older post
/// with a single picture without `imeta dim` reaches the store late, between the two oldest posts, while the reader is
/// at the top. The reader drags down to the list's end and rests there. Only then the post's picture ends: it is wider
/// than the media box's cap (`HomeMediaLayout.capAspect`), and its box gets lower: the post being read stays only with
/// the end space the container adds. The picture's URL is picked
/// for the size the scripted resolvers answer, and the exercise records a missing workload when the shrink did not
/// leave less content below the screen's top than the screen shows.
extension HomeWorkloadSimulation {
  func endShrinkExercise() {
    let order = source.materializer.order
    guard order.count >= 2, order[order.count - 2].createdAt - order[order.count - 1].createdAt >= 2,
      let url = Self.widePictureURL(seed: seed)
    else {
      sim.record(.workloadMissing, "end shrink exercise: no room for a post between the two oldest posts")
      return
    }
    resolvers.parksGrowth = false
    resolvers.alwaysLoads.insert(url)
    sim.begin("end-shrink-top", moving: true)
    drag(by: -600)
    let tags: [Tag] = [["imeta", "url \(url)", "m image/jpeg"]]
    let post = HomeWorldPlan.authors[0].sign(
      createdAt: order[order.count - 1].createdAt + 1, kind: 1, tags: tags, content: "end shrink\n\(url)")
    world.storeLate(post)
    let row = HomeTimelineSource.rowID(post.id)
    sim.begin("end-shrink-stored", moving: false)
    for _ in 0..<60 where source.index(of: row) == nil { frames(1) }
    guard source.index(of: row) != nil else {
      sim.record(.workloadMissing, "end shrink exercise: the older post was not shown")
      return
    }
    sim.begin("end-shrink-scroll", moving: true)
    let growsRow = resolvers.growsRow
    resolvers.releaseParked()
    (resolvers.parksGrowth, resolvers.growsRow) = (true, { $0 == .image(url, .media) })
    drag(by: 600)
    (resolvers.parksGrowth, resolvers.growsRow) = (false, growsRow)
    resolvers.releaseParked()
    sim.begin("end-shrink", moving: false)
    let view = sim.collectionView
    var shrank = false
    for _ in 0..<120 where !shrank {
      let before = sim.controller.indexByID[row].map { sim.controller.layout.heights[$0] }
      let offset = view.contentOffset.y
      frame()
      guard let before, let index = sim.controller.indexByID[row] else { break }
      guard sim.controller.layout.heights[index] < before - 1 else { continue }
      shrank = true
      let rowsHeight = sim.controller.layout.top(of: sim.controller.layout.count)
      if offset > rowsHeight + view.adjustedContentInset.bottom - view.bounds.height { tally.endShrinks += 1 }
    }
    if tally.endShrinks == 0 {
      let why = shrank ? "the shrink left the rows covering the screen" : "the picture's box kept its size"
      sim.record(.workloadMissing, "end shrink exercise: \(why)")
    }
    frames(10)
  }

  /// A drag in steps of `step` until the list stops at its top or end (the steps kept inside the content). It ends
  /// without a frame at rest: the picture's job may end in the next one, and the exercise measures its box before.
  private func drag(by step: CGFloat) {
    sim.momentum.isTracking = true
    let view = sim.collectionView
    for _ in 0..<400 {
      let before = view.contentOffset.y
      frame(scroll: step)
      if view.contentOffset.y == before { break }
    }
    sim.momentum.isTracking = false
  }

  /// A URL the scripted resolvers load as a picture wider than the media box's cap.
  private static func widePictureURL(seed: UInt64) -> String? {
    (0..<256).lazy.map { "https://media.example.com/end-\(seed)-\($0).jpg" }.first { url in
      let size = WorkloadResolvers.picture(for: url)
      let aspect = PictureSize(scaling: size.sourceWidth, size.sourceHeight).map(HomeMediaLayout.picture)
      return aspect.map { $0 > HomeMediaLayout.capAspect } ?? false
    }
  }
}
