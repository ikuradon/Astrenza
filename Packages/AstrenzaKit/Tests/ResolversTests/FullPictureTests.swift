import Foundation
import HTTPFetch
import ResolverCore
import Testing

@testable import Resolvers

/// What the full screen shows (docs/spec.md, "A post in a list"): the file the timeline downloaded, decoded larger than
/// its thumbnails, within a limit.
@Suite(.hangCap)
struct FullPictureTests {
  static let url = "https://media.example.com/a.jpg"

  /// A cache that showed the picture in a box.
  static func cache(_ picture: Data, _ directory: URL) async -> (ImageCache, FakeDownloads) {
    let downloads = FakeDownloads([url: picture])
    let cache = ImageCache(pixelSizes: [.media: 1_320], directory: directory) { downloads.download($0, $1) }
    #expect(await cache.load(url, .media))
    return (cache, downloads)
  }

  @Test(arguments: [(5_000, 4_096), (3_000, 3_000), (400, 400)])
  func thePictureIsSharperThanItsThumbnailAndBounded(_ width: Int, shown: Int) async throws {
    let directory = scratchDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let (cache, downloads) = await Self.cache(try jpeg(width: width, height: width / 2, orientation: 1), directory)
    let thumbnail = try #require(cache.image(Self.url, .media))
    let full = try #require(await cache.full(Self.url))
    #expect(full.pixelWidth == shown && full.pixelHeight == shown / 2)
    #expect(full.pixelWidth > thumbnail.pixelWidth || thumbnail.isWhole)
    #expect(thumbnail.isWhole == (width <= 1_320))
    // The same shape, so that it takes the thumbnail's place without a move.
    #expect(full.sourceWidth == thumbnail.sourceWidth && full.sourceHeight == thumbnail.sourceHeight)
    #expect(cache.image(Self.url, .media)?.cgImage === thumbnail.cgImage, "it took the thumbnail's place in memory")
    #expect(downloads.asked == [Self.url])
  }

  /// A picture too large for the lists opens, and one that is too large for that as well says so.
  @Test(arguments: [(9, true), (21, false)])
  func aPictureIsTooLargeForTheListsFirst(mebibytes: Int, opens: Bool) async throws {
    let picture = try jpeg(width: 400, height: 200, orientation: 1) + Data(count: mebibytes << 20)
    let downloads = FakeDownloads([Self.url: picture])
    let cache = ImageCache(pixelSizes: [.media: 1_320], directory: nil) { downloads.download($0, $1) }
    #expect(await cache.loadOutcome(Self.url, .media) == .refused)
    switch await cache.original(Self.url) {
    case .ready(let image): #expect(opens && image.pixelWidth == 400)
    case .tooLarge: #expect(!opens)
    case .failed: Issue.record("it did not come")
    }
  }

  /// The system took the file: the thumbnail stays, and nothing is downloaded again.
  @Test func withoutTheFileThereIsNoneAndNoDownload() async throws {
    let directory = scratchDirectory()
    let (cache, downloads) = await Self.cache(try png(width: 2_000, height: 1_000), directory)
    try FileManager.default.removeItem(at: directory)
    #expect(await cache.full(Self.url) == nil && downloads.asked == [Self.url])
  }
}
