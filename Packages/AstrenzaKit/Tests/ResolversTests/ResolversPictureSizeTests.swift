import CoreGraphics
import Foundation
import HTTPFetch
import ImageIO
import ResolverCore
import Testing
import UniformTypeIdentifiers

@testable import Resolvers

/// A JPEG stored `width` x `height` pixels with the EXIF `orientation` given, made here (no network).
func jpeg(width: Int, height: Int, orientation: Int) throws -> Data {
  let context = try #require(
    CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
  context.setFillColor(CGColor(red: 0.6, green: 0.4, blue: 0.2, alpha: 1))
  context.fill(CGRect(x: 0, y: 0, width: width, height: height))
  let image = try #require(context.makeImage())
  let data = NSMutableData()
  let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
  CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
  #expect(CGImageDestinationFinalize(destination))
  return data as Data
}

/// A media picture announces the size of the picture it was decoded from, its orientation applied, never its
/// thumbnail's: the app's grid cell and single box thumbnails of the same bytes round to different aspects, and a box
/// that learned one size must never learn another from the same picture.
@Suite(.timeLimit(.minutes(1)))
struct ResolversPictureSizeTests {
  /// The app's thumbnail sides for a grid cell's picture and a single box's.
  static let sizes: [ImageUse: Int] = [.avatar: 20, .mediaCell: 880, .media: 1_320, .preview: 640]

  static func announced(
    _ jobs: [(String, ImageUse)], _ downloads: FakeDownloads
  ) async -> [ResolveResult] {
    let resolvers = Resolvers(
      environment: ResolversShellTests.environment(nip05: TableNIP05([:]), downloads: downloads, pixelSizes: sizes))
    let stream = await resolvers.results()
    var all: [ResolveResult] = []
    for (url, use) in jobs {
      await resolvers.send(.window(visible: [.image(url, use)], ahead: []))
      all += await ResolversShellTests.collect(stream, count: 2)
    }
    return all.filter { if case .pictureSize = $0 { true } else { false } }
  }

  @Test func theSameBytesAnnounceTheSameSizeAtEveryThumbnailSize() async throws {
    let url = "https://media.example.com/a.jpg"
    let downloads = FakeDownloads([url: try png(width: 2_350, height: 2_000)])
    let size = try #require(PictureSize(width: 2_350, height: 2_000))
    let first = await Self.announced([(url, .mediaCell), (url, .media), (url, .preview), (url, .media)], downloads)
    #expect(first == Array(repeating: .pictureSize(url, size), count: 4))
    // A reload, the memory gone: the same bytes decoded again announce the same size.
    #expect(await Self.announced([(url, .media), (url, .mediaCell)], downloads) == [first[0], first[0]])
  }

  /// A picture whose EXIF orientation turns it a quarter shows as tall as it is stored wide.
  @Test func aTurnedPictureAnnouncesTheSizeItShowsAt() async throws {
    let url = "https://media.example.com/turned.jpg"
    let downloads = FakeDownloads([url: try jpeg(width: 400, height: 200, orientation: 6)])
    let size = try #require(PictureSize(width: 200, height: 400))
    #expect(
      await Self.announced([(url, .media), (url, .mediaCell)], downloads) == [
        .pictureSize(url, size), .pictureSize(url, size),
      ])
  }

  /// A size beyond the sides a size may have is scaled down at its aspect, so a long panorama still teaches its box.
  @Test func aSizeBeyondTheSidesIsScaledDownAtItsAspect() throws {
    #expect(PictureSize(scaling: 2_350, 2_000) == PictureSize(width: 2_350, height: 2_000))
    #expect(PictureSize(scaling: 400_000, 2_000) == PictureSize(width: 100_000, height: 500))
    #expect(PictureSize(scaling: 64 << 20, 1) == PictureSize(width: 100_000, height: 1))
    #expect(PictureSize(scaling: 0, 10) == nil && PictureSize(scaling: 10, -1) == nil)
  }
}
