import CoreGraphics
import HomeTimeline
import SwiftUI
import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// The scan row keeps one height through every count, label and load (decision 0005, "The window's shape"): a recount, a
/// tap, a failed read and its reason draw inside it, at the widths of an iPhone SE (3rd generation) and an iPhone 17 Pro
/// and the narrowest width, from the default to the largest accessibility Dynamic Type size. It is the gap row's height,
/// so a gap row and the scan row trade places without a height change.
@MainActor @Suite(.serialized)
struct HomeScanRowLayoutTests {
  static let states: [HomeScan] = [
    HomeScan(count: 1), HomeScan(count: 12), HomeScan(count: 999), HomeScan(count: 1_000), HomeScan(count: 87_654),
    HomeScan(count: 999, load: .loading),
    HomeScan(count: 999, load: .failed(String(repeating: "A reason long enough to wrap twice on a phone ", count: 4))),
  ]

  @Test(arguments: ProfileLayoutTests.sizes, ProfileLayoutTests.widths)
  func theScanRowKeepsTheGapRowsHeightInEveryState(size: DynamicTypeSize, width: CGFloat) {
    let cache = RowHeightCache(key: .init(dynamicTypeSize: size, width: width), scale: 3)
    let heights = Self.states.map {
      cache.measure(TimelineRowModel(id: HomeTimelineSource.scanRowID, content: .homeScan($0)))
    }
    let gap = HomeGap(range: 100...200, load: .idle)
    let gapHeights = [HomeLoadEnd.newer, .older].map { end in
      let row = TimelineRowModel(id: HomeGap.rowID(lowerBound: 100), content: .homeGap(gap))
      row.loadEnd = end
      return cache.measure(row)
    }
    let gapHeight = gapHeights[0]
    #expect(Set(gapHeights).count == 1, "the arrow changes the gap row's height: \(gapHeights)")
    #expect(Set(heights) == [gapHeight], "width \(width), \(size): \(zip(Self.states, heights).map { "\($0) \($1)" })")
  }

  /// "Show N more posts" up to 999, then "Show 999+ more posts", and "Loading posts…" while a read runs.
  @Test func theLabelNamesTheCountUpTo999() {
    #expect(HomeScan(count: 999).label == "Show 999 more posts")
    #expect(HomeScan(count: 1_000).label == "Show 999+ more posts")
    #expect(HomeScan(count: 1_000, load: .loading).label == "Loading posts…")
    #expect(HomeScan(count: 3, load: .failed("no")).reason == "no")
  }
}
