import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza

/// Pixel alignment of the collection's row height cache.
@MainActor
struct RowHeightCacheTests {
  /// An announced growth on a measured height is exact: 240⅓ pt + 35 pt is 275⅓ pt, not one pixel more
  /// from float noise (which an idle re-measure would then correct, a height change outside any batch).
  @Test func assumedGrowthOfAnAlignedHeightIsExact() {
    let cache = RowHeightCache(key: .init(dynamicTypeSize: .large, width: 402), scale: 3)
    let id = TimelineRowID("a")
    for (old, points) in [(240.0 + 1.0 / 3, 35.0), (1059.0 + 2.0 / 3, 435.0), (230.0, 35.0), (327.0 + 1.0 / 3, 202.0)] {
      let assumed = cache.assume(id, height: CGFloat(old + points))
      #expect(Int((assumed * 3).rounded()) == Int(((old + points) * 3).rounded()), "\(old) + \(points) -> \(assumed)")
    }
    // A real fraction of a pixel still rounds up (content is never clipped).
    #expect(cache.assume(id, height: 100.1) == 100 + 1.0 / 3)
    #expect(cache.assume(id, height: 100 + 1.0 / 3 + 0.01) == 100 + 2.0 / 3)
  }
}
