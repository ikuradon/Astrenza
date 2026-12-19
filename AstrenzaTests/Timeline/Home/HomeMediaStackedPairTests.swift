import CoreGraphics
import HomeTimeline
import NostrKit
import SwiftUI
import Testing
import TimelineRows
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// A landscape pair stacked (decision 0002, "Content-sized rows") at both ends of the sizes `dim` accepts: the frame is
/// both rows at the column's width and the 2 pt gap between them, at most the cap height (the column's width / 1.14);
/// each row is the picture's height at its aspect clamped to the widest box, so neither tile is ever empty or negative
/// and the frame is finite, at every width and Dynamic Type size.
@MainActor @Suite(.serialized)
struct HomeMediaStackedPairTests {
  /// Two `dim`s and the rows' height they give, in hundredths of the column's width.
  struct Pair {
    let first: String
    let second: String
    let rows: Double
  }

  /// The widest twice, the nearest square landscape twice, the widest with the nearest square, the widest with a 3:1,
  /// and the widest box twice.
  static let pairs: [Pair] = [
    Pair(first: "100000x1", second: "100000x1", rows: 200.0 / 3),
    Pair(first: "1001x1000", second: "1001x1000", rows: 200),
    Pair(first: "100000x1", second: "1001x1000", rows: 400.0 / 3),
    Pair(first: "100000x1", second: "3000x1000", rows: 200.0 / 3),
    Pair(first: "3000x1000", second: "3000x1000", rows: 200.0 / 3),
  ]

  @Test(arguments: HomeMediaViewTests.sizes, HomeMediaViewTests.widths)
  func aStackedPairsTilesStayInsideAFiniteFrameAtEveryDim(size: DynamicTypeSize, width: CGFloat) throws {
    let column = HomeMediaViewTests.column(width: width, size: size)
    let urls = Array(HomeMediaViewTests.urls.prefix(2))
    for (index, pair) in Self.pairs.enumerated() {
      let label: Comment = "\(pair.first) and \(pair.second), width \(width), \(size)"
      let post = try HomeMediaViewTests.post(
        urls.joined(separator: " "),
        tags: [["imeta", "url \(urls[0])", "dim \(pair.first)"], ["imeta", "url \(urls[1])", "dim \(pair.second)"]],
        second: 100 + Int64(index))
      let media = HomeMediaViewTests.media(post)
      let layout = try #require(HomeTimelineSource.layout(of: post).media)
      guard case .grid(2, let stacked?) = layout else {
        Issue.record("not stacked: \(layout), \(label.rawValue)")
        continue
      }
      #expect((67...HomeMediaLayout.stackedCap).contains(stacked), label)
      let height = HomeMediaGeometry.frameHeight(layout, media: media, width: column)
      let expected = min(column * CGFloat(min(pair.rows.rounded(), 88)) / 100 + 2, column / 1.14)
      #expect(height.isFinite && abs(height - expected) < 0.001, "\(label.rawValue): \(height)")
      let tiles = HomeMediaGeometry.tiles(layout, media: media, in: CGSize(width: column, height: height))
      #expect(tiles.count == 2, label)
      #expect(tiles.allSatisfy { $0.height > 0 && $0.width == column && $0.minY >= 0 }, "\(label.rawValue): \(tiles)")
      #expect(abs(tiles[1].minY - tiles[0].maxY - 2) < 0.001 && abs(tiles[1].maxY - height) < 0.001, label)
      let measured = HomeMediaViewTests.pixels(post, column: column, size: size)
      #expect(abs(measured - HomeMediaViewTests.pixels(height)) <= 1, "\(label.rawValue): \(measured) px")
    }
  }
}
