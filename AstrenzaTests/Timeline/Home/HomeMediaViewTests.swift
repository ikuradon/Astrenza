import CoreGraphics
import HTTPFetch
import HomeTimeline
import NostrKit
import ResolverCore
import Resolvers
import SwiftUI
import Testing
import TimelineRows
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// The media frame and its boxes (decision 0002, "Content-sized rows"): a single picture at its aspect up to the cap
/// height (the column's width / 1.14), narrower and left-aligned below it down to half the column, centre-cropped
/// beyond; a video at its aspect at the column's width; grids in a 16:9 frame, a landscape pair stacked. Measured on the
/// real view at the widths of an iPhone SE (3rd generation), an iPhone 17 Pro and the narrowest width, at the default
/// and a large Dynamic Type size; the badges and the "+N" tile size nothing.
@MainActor @Suite(.serialized)
struct HomeMediaViewTests {
  nonisolated static let widths: [CGFloat] = [320, 375, 402]
  nonisolated static let sizes: [DynamicTypeSize] = [.large, .xxxLarge]
  static let author = HomeFixtures.key(1)
  static let urls = (0..<7).map { "https://media.example.com/\($0).jpg" }

  /// The column the media take: the row's width less its padding, the avatar (scaled with Dynamic Type) and the gap
  /// beside it.
  static func column(width: CGFloat, size: DynamicTypeSize) -> CGFloat {
    let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
    let avatar = UIFontMetrics(forTextStyle: .body).scaledValue(
      for: TimelineLayoutPolicy.avatarSize, compatibleWith: traits)
    return width - 32 - avatar - 10
  }

  static func post(_ content: String, tags: [NostrKit.Tag] = [], second: Int64 = 100) throws -> HomePost {
    var home = HomeMaterializer(authors: [author])
    let event = HomeFixtures.event(author, second, tags: tags, content: content)
    _ = home.start([event], cut: false)
    return try #require(home.post(event.id))
  }

  static func media(_ post: HomePost) -> [HomeMedia] {
    if case .media(let media) = post.body { return media }
    return []
  }

  /// The view's height at `column` points wide, in whole pixels at 3x. SwiftUI rounds the frame to the pixel grid, so it
  /// can be a pixel over the frame's exact height; the same post always measures the same.
  static func pixels(_ post: HomePost, column: CGFloat, size: DynamicTypeSize) -> Int {
    let host = UIHostingController(
      rootView: HomeMediaView(post: post, media: media(post)).environment(\.dynamicTypeSize, size))
    return pixels(host.sizeThatFits(in: CGSize(width: column, height: .greatestFiniteMagnitude)).height)
  }

  static func pixels(_ value: CGFloat) -> Int { Int((value * 3).rounded()) }

  static func rowHeight(_ post: HomePost, width: CGFloat, size: DynamicTypeSize) -> CGFloat {
    let cache = RowHeightCache(key: .init(dynamicTypeSize: size, width: width), scale: 3)
    return cache.measure(TimelineRowModel(id: TimelineRowID(post.id.hex), content: .post(post)))
  }

  /// A single picture of each aspect, from its `dim`: the frame and the box as the policy says, measured on the view.
  @Test(arguments: sizes, widths)
  func aSinglePicturesBoxFollowsItsAspectUpToTheCap(size: DynamicTypeSize, width: CGFloat) throws {
    let display = ResolverDisplay.shared
    let saved = (display.images, display.mobileData)
    defer { (display.images, display.mobileData) = saved }
    (display.images, display.mobileData) = (nil, false)
    let column = Self.column(width: width, size: size)
    let cap = column / 1.14
    for hundredths in [350, 300, 178, 133, 114, 100, 75, 57, 30] {
      let url = Self.urls[0]
      let post = try Self.post(url, tags: [["imeta", "url \(url)", "dim \(hundredths)x100"]])
      let aspect = CGFloat(hundredths) / 100
      let expected: CGSize =
        aspect >= 1.14
        ? CGSize(width: column, height: column / min(aspect, 3))
        : CGSize(width: cap * max(aspect, 0.57), height: cap)
      let layout = try #require(HomeTimelineSource.layout(of: post).media)
      let frame = CGSize(
        width: column, height: HomeMediaGeometry.frameHeight(layout, media: Self.media(post), width: column))
      #expect(Self.pixels(frame.height) == Self.pixels(expected.height), "\(hundredths), width \(width), \(size)")
      let box = HomeMediaGeometry.tiles(layout, media: Self.media(post), in: frame)
      #expect(box.count == 1)
      #expect(abs(box[0].width - expected.width) < 0.001 && box[0].minX == 0, "\(hundredths): \(box)")
      #expect(Self.pixels(box[0].height) == Self.pixels(expected.height))
      let measured = Self.pixels(post, column: column, size: size)
      #expect(
        abs(measured - Self.pixels(expected.height)) <= 1, "\(hundredths), width \(width), \(size): \(measured) px")
      #expect(Self.pixels(post, column: column, size: size) == measured, "measured twice")
    }
  }

  /// The view inside the row gets the column's width: the row with media is the frame (and the stack's spacing) taller
  /// than the same row without.
  @Test(arguments: sizes, widths)
  func theRowGivesTheMediaTheColumnsWidth(size: DynamicTypeSize, width: CGFloat) throws {
    let url = Self.urls[0]
    let with = try Self.post("text \(url)", tags: [["imeta", "url \(url)", "dim 200x100"]])
    let without = try Self.post("text", second: 101)
    let column = Self.column(width: width, size: size)
    let difference = Self.rowHeight(with, width: width, size: size) - Self.rowHeight(without, width: width, size: size)
    #expect(abs(difference - (column / 2 + 8)) <= 0.34, "width \(width), \(size): \(difference)")
  }

  /// A video keeps its rule: its `dim`, else 16:9, clamped to 0.75...3, at the column's width.
  @Test(arguments: widths)
  func aVideoTakesTheColumnsWidthAtItsAspect(width: CGFloat) throws {
    let column = Self.column(width: width, size: .large)
    let video = "https://media.example.com/v.mp4"
    for (dim, aspect) in [(nil, 16.0 / 9.0), ("1000x2000", 0.75), ("4000x1000", 3.0), ("1000x1000", 1.0)] {
      let tags: [NostrKit.Tag] = dim.map { [["imeta", "url \(video)", "dim \($0)"]] } ?? []
      let post = try Self.post(video, tags: tags)
      let expected = Self.pixels(column / CGFloat(aspect))
      #expect(abs(Self.pixels(post, column: column, size: .large) - expected) <= 1, "\(String(describing: dim))")
    }
  }

  /// Grids of two, three, four and seven, without `dim` and with every `dim` landscape: a 16:9 frame (a landscape pair
  /// stacked as tall as both and the gap, up to the cap), tiles inside it with 2 pt gaps; the "+N" tile counts the items not shown.
  @Test(arguments: widths)
  func gridsFillTheirFrameInBothOrientations(width: CGFloat) throws {
    let column = Self.column(width: width, size: .large)
    for count in [2, 3, 4, 7] {
      for landscape in [false, true] {
        let urls = Array(Self.urls.prefix(count))
        let tags: [NostrKit.Tag] = landscape ? urls.map { ["imeta", "url \($0)", "dim 3000x1000"] } : []
        let post = try Self.post(urls.joined(separator: " "), tags: tags)
        let layout = try #require(HomeTimelineSource.layout(of: post).media)
        let media = Self.media(post)
        let height = HomeMediaGeometry.frameHeight(layout, media: media, width: column)
        let label: Comment = "\(count), landscape \(landscape), width \(width)"
        if count == 2 && landscape {
          #expect(layout == .grid(count: 2, stacked: 67))
          #expect(Self.pixels(height) == Self.pixels(column * 0.67 + 2), label)
        } else {
          #expect(Self.pixels(height) == Self.pixels(column * 9 / 16), label)
        }
        #expect(abs(Self.pixels(post, column: column, size: .large) - Self.pixels(height)) <= 1, label)
        let tiles = HomeMediaGeometry.tiles(layout, media: media, in: CGSize(width: column, height: height))
        #expect(tiles.count == min(count, 4), label)
        let frame = CGRect(x: 0, y: 0, width: column, height: height)
        for (index, tile) in tiles.enumerated() {
          #expect(frame.insetBy(dx: -0.001, dy: -0.001).contains(tile), "\(label.rawValue): tile \(index) \(tile)")
          for other in tiles[(index + 1)...] {
            #expect(tile.intersection(other).width * tile.intersection(other).height < 0.001, label)
          }
        }
        let area = tiles.map { $0.width * $0.height }.reduce(0, +)
        #expect(area < column * height && area > column * height - 3 * 2 * max(column, height), label)
        Self.checkForm(count: count, landscape: landscape, tiles: tiles, frame: frame.size, label)
      }
    }
    #expect(HomeMediaGeometry.hiddenCount(4) == 0)
    #expect(HomeMediaGeometry.hiddenCount(5) == 2)
    #expect(HomeMediaGeometry.hiddenCount(7) == 4)
  }

  static func checkForm(count: Int, landscape: Bool, tiles: [CGRect], frame: CGSize, _ label: Comment) {
    let (column, height) = (frame.width, frame.height)
    let half = (column - 2) / 2
    switch (count, landscape) {
    case (2, false):
      #expect(tiles.allSatisfy { abs($0.width - half) < 0.001 && abs($0.height - height) < 0.001 }, label)
    case (2, true):
      #expect(tiles.allSatisfy { abs($0.width - column) < 0.001 }, label)
      #expect(abs(tiles[0].height - tiles[1].height) < 0.001, label)
    case (3, false):
      #expect(abs(tiles[0].height - height) < 0.001 && abs(tiles[0].width - half) < 0.001, label)
      #expect(abs(tiles[1].minX - (half + 2)) < 0.001 && abs(tiles[2].minY - tiles[1].maxY - 2) < 0.001, label)
    case (3, true):
      #expect(abs(tiles[0].width - column) < 0.001, label)
      #expect(abs(tiles[0].height - 2 * tiles[1].height) < 0.001 && abs(tiles[1].width - half) < 0.001, label)
    default:
      #expect(tiles.allSatisfy { abs($0.width - half) < 0.001 && abs($0.height - (height - 2) / 2) < 0.001 }, label)
    }
  }

  /// The badges and the "+N" tile are overlays of a fixed font: a box with an `alt`, a tall picture's waves, a grid's
  /// "+N" with its picture loaded or not, at both Dynamic Type sizes, measure like the same box without them.
  @Test(arguments: sizes, widths)
  func badgesAndTheMoreTileChangeNoFrame(size: DynamicTypeSize, width: CGFloat) throws {
    let display = ResolverDisplay.shared
    let saved = (display.images, display.mobileData)
    defer { (display.images, display.mobileData) = saved }
    (display.images, display.mobileData) = (nil, false)
    let column = Self.column(width: width, size: size)
    let url = Self.urls[0]
    let plain = try Self.post(url, tags: [["imeta", "url \(url)", "dim 30x100"]])
    let alt = try Self.post(url, tags: [["imeta", "url \(url)", "dim 30x100", "alt a long description"]], second: 101)
    let base = Self.pixels(plain, column: column, size: size)
    #expect(Self.pixels(alt, column: column, size: size) == base)
    let four = try Self.post(Self.urls.prefix(4).joined(separator: " "))
    let seven = try Self.post(
      Self.urls.joined(separator: " "), tags: Self.urls.map { ["imeta", "url \($0)", "alt x"] })
    let grid = Self.pixels(four, column: column, size: size)
    #expect(Self.pixels(seven, column: column, size: size) == grid)
    let cache = ImageCache(pixelSizes: ImageCache.appPixelSizes, directory: nil) { _, _ in nil }
    for url in Self.urls {
      cache.keep(HomeResolverLayoutTests.picture(width: 900, height: 300), for: url, .mediaCell)
      cache.keep(HomeResolverLayoutTests.picture(width: 300, height: 900), for: url, .media)
    }
    display.images = cache
    #expect(Self.pixels(seven, column: column, size: size) == grid)
    #expect(Self.pixels(alt, column: column, size: size) == base)
    #expect(HomeMediaBlur.downsample(try #require(cache.image(Self.urls[3], .mediaCell)).cgImage)?.width == 12)
  }

  /// A picture too long for any box has soft waves where it is cut, and only there; a fitting one has the box it had.
  @Test func aLongPictureHasWavesWhereItIsCut() {
    func outline(_ long: CGFloat?, _ size: CGSize) -> Path {
      PictureOutline(long: long, cornerRadius: 8).path(in: CGRect(origin: .zero, size: size))
    }
    let tall = outline(1_179 / 2_556, CGSize(width: 160, height: 281))
    #expect(!tall.contains(CGPoint(x: 16, y: 1)) && tall.contains(CGPoint(x: 16, y: 6)))
    #expect(!tall.contains(CGPoint(x: 16, y: 280)) && tall.contains(CGPoint(x: 0.5, y: 140)))
    let wide = outline(4, CGSize(width: 320, height: 107))
    #expect((9..<98).contains { !wide.contains(CGPoint(x: 1, y: CGFloat($0))) })
    #expect((9..<311).allSatisfy { wide.contains(CGPoint(x: CGFloat($0), y: 0.5)) })
    let whole = CGRect(x: 0, y: 0, width: 160, height: 200)
    #expect(outline(nil, whole.size) == RoundedRectangle(cornerRadius: 8).path(in: whole))
  }
}

/// The size of the pictures chosen under "Display" (docs/spec.md).
extension HomeMediaViewTests {
  /// Small ones take half of the text's width and stand at its left edge, whatever the spacing.
  @Test(.hangCap, arguments: [RowLook.Density.roomy, .normal, .compact])
  func smallPicturesStandAtTheTextsLeftEdge(density: RowLook.Density) async throws {
    let display = ResolverDisplay.shared
    let saved = (display.images, display.mobileData)
    defer { (display.images, display.mobileData) = saved }
    (display.images, display.mobileData) = (nil, false)
    let url = Self.urls[0]
    let post = try Self.post(url, tags: [["imeta", "url \(url)", "dim 1600x900"]])
    let large = try await Self.box(of: post, look: RowLook(density: density, pictures: .large))
    let small = try await Self.box(of: post, look: RowLook(density: density, pictures: .small))
    #expect(abs(large.width - Self.column(width: 370, size: .large)) < 0.5, "\(large)")
    #expect(abs(small.width - large.width / 2) < 0.5 && abs(small.minX - large.minX) < 0.5, "\(small), \(large)")
  }

  /// Where the post's picture is in the window, in a row of a list.
  private static func box(of post: HomePost, look: RowLook) async throws -> CGRect {
    let item = try #require(
      MediaViewerItem(media: media(post), tapped: 0, place: MediaPlace(row: post.id, post: post.id)))
    let row = CollectionRowContent(
      row: TimelineRowModel(id: TimelineRowID(post.id.hex), content: .post(post)), dynamicTypeSize: .large, look: look,
      activation: .none)
    let window = try HomeLatePictureTests.window(showing: UIHostingController(rootView: row))
    defer { window.isHidden = true }
    window.layoutIfNeeded()
    await eventually { MediaBoxes.shared.box(of: item).map { $0.width > 0 } == true }
    return try #require(MediaBoxes.shared.box(of: item))
  }
}
