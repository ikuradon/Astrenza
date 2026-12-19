import CoreGraphics
import HTTPFetch
import Testing

@testable import Astrenza

/// The full-screen viewer holds at most the shown picture itself (decision 0002, "Media viewer"): paging drops the one
/// it held, and a load that ends after its picture was paged away is dropped, so paging through many pictures never
/// piles them up in memory.
struct MediaViewerLoadedTests {
  static func picture() throws -> DecodedImage {
    let context = try #require(
      CGContext(
        data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    return DecodedImage(cgImage: try #require(context.makeImage()))
  }

  static let urls = (0..<40).map { "https://media.example.com/\($0).jpg" }

  @Test func pagingThroughManyPicturesHoldsOnlyTheShownOne() throws {
    let image = try Self.picture()
    var loaded = MediaViewerLoaded()
    // Forward, then back: each step shows another picture.
    for url in Self.urls + Self.urls.dropLast().reversed() {
      loaded.show(url)
      #expect(loaded.isEmpty && loaded.image(url) == nil)
      loaded.finished(url, image)
      #expect(loaded.count == 1 && loaded.image(url) != nil)
    }
    // Shown again: the same picture is still held.
    loaded.show(Self.urls[0])
    #expect(loaded.count == 1)
  }

  @Test func aLoadThatEndsAfterItsPictureWasPagedAwayIsDropped() throws {
    let image = try Self.picture()
    var loaded = MediaViewerLoaded()
    loaded.show(Self.urls[0])
    loaded.show(Self.urls[1])
    loaded.finished(Self.urls[0], image)
    #expect(loaded.isEmpty && loaded.image(Self.urls[0]) == nil && loaded.image(Self.urls[1]) == nil)
    loaded.finished(Self.urls[1], image)
    #expect(loaded.count == 1 && loaded.image(Self.urls[1]) != nil)
  }
}
