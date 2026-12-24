import AstrenzaCore
import Foundation
import HTTPFetch
import ResolverCore
import Synchronization
import Testing

@testable import Resolvers

/// Mobile data mode (R7) and refusals in the resolver shell.
extension ResolversShellTests {
  /// A download refused for its size would be refused again: later windows do not ask for it, even past the wait after
  /// a failure, until mobile data mode changes.
  @Test func aRefusedDownloadIsNotAskedAgainUntilTheModeChanges() async throws {
    let emoji = "https://img.example.com/e.png"
    let downloads = FakeDownloads([emoji: try png(width: 40, height: 40) + Data(count: 300 << 10)])
    let clock = Mutex(Instant.seconds(1000))
    let resolvers = Resolvers(
      environment: Self.environment(nip05: TableNIP05([:]), downloads: downloads, now: { clock.withLock { $0 } }))
    let window = ResolveScheduler.Input.window(visible: [.image(emoji, .emoji)], ahead: [])
    await resolvers.send(window)
    await resolvers.jobsEnded()
    #expect(await resolvers.scheduler.refused == [.image(emoji, .emoji)])
    clock.withLock { $0 = .seconds(1000 + 600) }
    await resolvers.send(window)
    await resolvers.jobsEnded()
    #expect(downloads.asked == [emoji])
    // In mobile data mode it is not downloaded anyway (R7); back out of it, it is asked again.
    await resolvers.send(.mobileData(true))
    await resolvers.send(window)
    await resolvers.jobsEnded()
    #expect(downloads.asked == [emoji])
    await resolvers.send(.mobileData(false))
    await resolvers.send(window)
    await resolvers.jobsEnded()
    #expect(downloads.asked == [emoji, emoji])
  }

  /// R7: in mobile data mode an avatar or an emoji shows what memory or the disk holds, downloads nothing else, and
  /// downloads after a tap on its box or once the mode ends.
  @Test func inMobileDataModeAvatarsAndEmojiComeFromTheCacheUntilATap() async throws {
    let directory = scratchDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let cached = "https://img.example.com/cached.png"
    let tapped = "https://img.example.com/tapped.png"
    let later = "https://img.example.com/later.png"
    let picture = try png(width: 40, height: 40)
    let earlier = FakeDownloads([cached: picture])
    #expect(await ImageCache(pixelSizes: [:], directory: directory) { earlier.download($0, $1) }.load(cached, .media))
    let downloads = FakeDownloads([cached: picture, tapped: picture, later: picture])
    let resolvers = Resolvers(
      environment: Self.environment(nip05: TableNIP05([:]), downloads: downloads, directory: directory))
    let stream = await resolvers.results()
    await resolvers.send(.mobileData(true))
    let window = ResolveScheduler.Input.window(
      visible: [.image(cached, .avatar), .image(tapped, .emoji), .image(later, .avatar)], ahead: [])
    await resolvers.send(window)
    #expect(await Self.collect(stream, count: 1) == [.image(cached, .avatar)])
    await resolvers.jobsEnded()
    #expect(downloads.asked.isEmpty)
    #expect(await resolvers.scheduler.refused == [.image(tapped, .emoji), .image(later, .avatar)])
    await resolvers.send(.tapped(.image(tapped, .emoji)))
    #expect(await Self.collect(stream, count: 1) == [.image(tapped, .emoji)])
    await resolvers.send(.mobileData(false))
    await resolvers.send(.window(visible: [.image(later, .avatar)], ahead: []))
    #expect(await Self.collect(stream, count: 1) == [.image(later, .avatar)])
    #expect(downloads.asked == [tapped, later])
  }

  /// Thousands of avatars and emoji the cache does not hold, in mobile data mode: each misses in its own task, so the
  /// ends reach the scheduler one by one instead of nesting a start in the end before it, and nothing is downloaded.
  @Test func thousandsOfMissesInMobileDataModeDownloadNothing() async throws {
    let downloads = FakeDownloads()
    let resolvers = Resolvers(environment: Self.environment(nip05: TableNIP05([:]), downloads: downloads))
    let jobs = (0..<2000).map { ResolveJob.image("https://img.example.com/\($0).png", $0 % 2 == 0 ? .avatar : .emoji) }
    await resolvers.send(.mobileData(true))
    await resolvers.send(.window(visible: Array(jobs.prefix(100)), ahead: Array(jobs.dropFirst(100))))
    await resolvers.jobsEnded()
    #expect(downloads.asked.isEmpty)
    #expect(await resolvers.scheduler.refused == Set(jobs))
    #expect(await resolvers.scheduler.running.isEmpty)
  }

  /// The mode changes to Wi-Fi while cache-only reads run (each window starts four pictures at once): whichever reads
  /// end after the change are judged then, so once the jobs settle every picture has downloaded and none stays
  /// refused. The scheduler tests show the same sequence step by step; this test does not hold a read open, so which
  /// jobs end after the change depends on timing, but the outcome does not.
  @Test func picturesReadFromTheCacheWhileTheModeTurnsToWiFiAllLoad() async throws {
    let directory = scratchDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let picture = try png(width: 40, height: 40)
    let urls = (0..<40).map { "https://img.example.com/flip-\($0).png" }
    let downloads = FakeDownloads(Dictionary(uniqueKeysWithValues: urls.map { ($0, picture) }))
    let resolvers = Resolvers(
      environment: Self.environment(nip05: TableNIP05([:]), downloads: downloads, directory: directory))
    let window = ResolveScheduler.Input.window(visible: urls.map { .image($0, .avatar) }, ahead: [])
    await resolvers.send(.mobileData(true))
    await resolvers.send(window)
    await resolvers.send(.mobileData(false))
    await resolvers.jobsEnded()
    await resolvers.send(window)
    await resolvers.jobsEnded()
    #expect(await resolvers.scheduler.refused.isEmpty)
    #expect(Set(downloads.asked) == Set(urls))
  }

  /// R7: a media or link preview picture that the disk holds shows in mobile data mode without a tap, like an avatar;
  /// one it does not hold downloads only after a tap on its box.
  @Test func inMobileDataModeMediaOnDiskShowsAndTheRestWaitsForATap() async throws {
    let directory = scratchDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let onDisk = "https://media.example.com/on-disk.jpg"
    let preview = "https://img.example.com/preview.png"
    let missing = "https://media.example.com/missing.jpg"
    let picture = try png(width: 40, height: 40)
    let earlier = FakeDownloads([onDisk: picture, preview: picture])
    let before = ImageCache(pixelSizes: [:], directory: directory) { earlier.download($0, $1) }
    #expect(await before.load(onDisk, .media))
    #expect(await before.load(preview, .preview))
    let downloads = FakeDownloads([onDisk: picture, preview: picture, missing: picture])
    let resolvers = Resolvers(
      environment: Self.environment(nip05: TableNIP05([:]), downloads: downloads, directory: directory))
    let stream = await resolvers.results()
    await resolvers.send(.mobileData(true))
    await resolvers.send(
      .window(visible: [.image(onDisk, .media), .image(preview, .preview), .image(missing, .mediaCell)], ahead: []))
    let size = try #require(PictureSize(width: 40, height: 40))
    #expect(
      Set(await Self.collect(stream, count: 4))
        == [
          .pictureSize(onDisk, size), .image(onDisk, .media), .pictureSize(preview, size), .image(preview, .preview),
        ])
    await resolvers.jobsEnded()
    #expect(downloads.asked.isEmpty)
    #expect(await resolvers.scheduler.refused == [.image(missing, .mediaCell)])
    await resolvers.send(.tapped(.image(missing, .mediaCell)))
    #expect(await Self.collect(stream, count: 2) == [.pictureSize(missing, size), .image(missing, .mediaCell)])
    #expect(downloads.asked == [missing])
  }

  /// A tap on a link's card is for that one read: a day later the list wants the old page again, which mobile data does
  /// not read without a new tap. Off mobile data it is read, and the picture it names by then is left to the lists that
  /// show it.
  @Test func aTappedPageIsNotReadAgainOnMobileData() async throws {
    let page = "https://example.com/page"
    let pictures = ["https://img.example.com/before.png", "https://img.example.com/after.png"]
    let reads = Mutex(0)
    let previews = LinkPreviewLoader { _ throws(HTTPSLoadError) in
      let read = reads.withLock { count in
        count += 1
        return count
      }
      let html =
        #"<meta property="og:title" content="T"><meta property="og:image" content="\#(pictures[min(read, 2) - 1])">"#
      return HTTPSResource(body: Data(html.utf8), mediaType: "text/html")
    }
    let picture = try png(width: 40, height: 40)
    let downloads = FakeDownloads(Dictionary(uniqueKeysWithValues: pictures.map { ($0, picture) }))
    let clock = Mutex(Instant.seconds(1000))
    let resolvers = Resolvers(
      environment: Self.environment(
        nip05: TableNIP05([:]), downloads: downloads, previews: previews, now: { clock.withLock { $0 } }))
    await resolvers.send(.mobileData(true))
    await resolvers.send(.tapped(.preview(page)))
    await resolvers.jobsEnded()
    #expect(reads.withLock { $0 } == 1)
    #expect(downloads.asked == [pictures[0]])
    clock.withLock { $0 = .seconds(1000 + 86_400) }
    await resolvers.send(.window(visible: [.preview(page)], ahead: []))
    await resolvers.jobsEnded()
    #expect(reads.withLock { $0 } == 1)
    await resolvers.send(.mobileData(false))
    await resolvers.jobsEnded()
    #expect(reads.withLock { $0 } == 2)
    #expect(downloads.asked == [pictures[0]])
  }
}
