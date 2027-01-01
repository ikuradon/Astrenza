import Foundation
import MediaServerCore
import NostrKit
import Resolvers
import Testing
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// The pictures of people and accounts that no list's resolvers load.
@MainActor @Suite(.hangCap)
struct AccountPicturesTests {
  @MainActor
  private final class Clock {
    var now = ContinuousClock.now
  }

  /// As in every list (`ResolveScheduler`): rows ask each time they come up, and a site that did not answer is asked
  /// again after five minutes, one whose answer is no picture never.
  @Test func aPictureThatDidNotComeIsAskedForAgainAfterFiveMinutes() async {
    let (gone, page) = ("https://gone.example.com/1.png", "https://media.example.com/page.html")
    let (sites, clock) = (PictureSites(), Clock())
    let pictures = AccountPictures(from: sites.cache(), now: { clock.now })
    func load() { pictures.load([gone, page], by: nil, mayDownload: true) }
    load()
    await eventually { pictures.loading.isEmpty }
    load()
    #expect(pictures.loading.isEmpty)
    clock.now += .seconds(299)
    load()
    #expect(pictures.loading.isEmpty)
    clock.now += .seconds(2)
    load()
    #expect(pictures.loading == [gone])
    await eventually { pictures.loading.isEmpty }
    #expect(sites.asked == [gone: 2, page: 1])
  }

  /// On mobile data only the preview server is asked. What it did not hand over comes from its own site as soon as there
  /// is Wi-Fi.
  @Test func wiFiAsksAtOnceForWhatThePreviewServerDidNotHandOver() async throws {
    let account = FixtureData.writerKey.publicKey
    let backend = FakeBackend()
    try RemoteSignerAccountTests.connect(in: backend)
    let server = FixtureMediaServer(.open, patience: .zero)
    backend.mediaServers = server.parts
    let writer = AccountWriter(account: account, activity: OwnActivityModel(account: account), backend: backend)
    let model = MediaServerModel(writer: writer, network: .mobileData)
    await model.connect(to: FixtureMediaServer.address)
    server.becomes(.silent)
    let (sites, picture) = (PictureSites(), "https://media.example.com/1.png")
    let pictures = AccountPictures(from: sites.cache())
    pictures.load([picture], by: model.route, mayDownload: true)
    await eventually { pictures.loading.isEmpty }
    #expect(pictures.loaded.isEmpty && sites.asked.isEmpty)
    model.route.setNetwork(.wifi)
    pictures.load([picture], by: model.route, mayDownload: true)
    await eventually { pictures.loading.isEmpty }
    #expect(pictures.loaded[picture] != nil && sites.asked == [picture: 1])
  }
}

/// Made-up sites, and a cache over them: every picture is there, but at a host that is gone, and a page is none.
@MainActor
final class PictureSites {
  private(set) var asked: [String: Int] = [:]
  private let square = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData {
    UIColor.red.setFill()
    $0.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
  }

  func cache() -> ImageCache {
    ImageCache(pixelSizes: ImageCache.appPixelSizes, directory: nil) { (url, _) -> ImageCache.Download in
      await self.answer(url)
    }
  }

  private func answer(_ url: URL) -> ImageCache.Download {
    asked[url.absoluteString, default: 0] += 1
    if url.host() == "gone.example.com" { return .failed }
    return .bytes(url.pathExtension == "png" ? square : Data("<html></html>".utf8))
  }
}
