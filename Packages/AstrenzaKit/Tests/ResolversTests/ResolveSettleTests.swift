import AstrenzaCore
import Foundation
import HomeTimeline
import NostrKit
import NostrTestSupport
import ResolverCore
import Testing

@testable import Resolvers

/// The resolvers go idle when the pictures of the resolve window do not all fit in the image cache's memory: each load
/// evicts another wanted picture, its result changes a row, and the changed row sends the window again, as the home
/// timeline does, but a picture delivered to a row that stayed in the window is not asked for again.
struct ResolveSettleTests {
  static let author = TestSigner(label: "settle-author")
  static let pictures = (0..<16).map { "https://img.example.com/\($0).png" }
  static let visibleRows = 2

  @Test func theResolversSettleWhenTheWindowsPicturesExceedTheMemory() throws {
    let picture = try #require(ImageCache.decode(try png(width: 400, height: 300), .media, side: 400))
    let cost = picture.pixelWidth * picture.pixelHeight * 4
    let size = try #require(PictureSize(width: picture.pixelWidth, height: picture.pixelHeight))
    let cache = ImageCache(pixelSizes: [.media: 400], directory: nil, memoryCapacity: 4 * cost + 1) { _, _ in nil }
    let events = Self.pictures.enumerated().map { index, url in
      Self.author.sign(createdAt: 200 - Int64(index), kind: 1, content: url)
    }
    var home = HomeMaterializer(authors: [Self.author.publicKey])
    _ = home.start(
      events, context: [Self.author.sign(createdAt: 50, kind: 0, content: #"{"name":"author"}"#)], cut: false)
    var window = HomeResolveWindow()
    var scheduler = ResolveScheduler()
    let now = Instant(milliseconds: 0)
    var running: [ResolveJob] = []
    var loads: [String] = []

    func sendWindow() {
      let posts = events.compactMap { home.post($0.id) }
      let jobs = window.jobs(
        visible: Array(posts.prefix(Self.visibleRows)), ahead: Array(posts.dropFirst(Self.visibleRows)),
        ready: { cache.image($0, $1) != nil }, loadable: { _ in true })
      running += started(scheduler.handle(.window(visible: jobs.visible, ahead: jobs.ahead), now: now))
    }

    sendWindow()
    // A generous cap on the jobs run: a loop that never settles fails here.
    var steps = 0
    while let job = running.first, steps < 500 {
      steps += 1
      running.removeFirst()
      guard case .image(let url, let use) = job else { continue }
      cache.keep(picture, for: url, use)
      loads.append(url)
      // As the resolvers announce a media picture: its size, then the picture (a single picture without `dim` is asked
      // for again until its box knows its size).
      let results = [ResolveResult.pictureSize(url, size), .image(url, use)]
      window.received(results)
      _ = home.apply(results)
      running += started(scheduler.handle(.finished(job, succeeded: true), now: now))
      sendWindow()
    }
    #expect(running.isEmpty, "still loading after \(steps) loads")
    #expect(loads.sorted() == Self.pictures.sorted())
    // The rows on screen keep their pictures: the window reads them last, so the loads ahead evict others first.
    for url in Self.pictures.prefix(Self.visibleRows) { #expect(cache.image(url, .media) != nil, "\(url)") }
  }

  func started(_ commands: [ResolveScheduler.Command]) -> [ResolveJob] {
    commands.compactMap { if case .start(let job) = $0 { job } else { nil } }
  }
}
