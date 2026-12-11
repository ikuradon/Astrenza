import AstrenzaCore
import CoreGraphics
import Foundation
import HTTPFetch
import ImageIO
import NostrKit
import NostrTestSupport
import ResolverCore
import Sync
import Synchronization
import Testing
import UniformTypeIdentifiers

@testable import Resolvers

/// A PNG of `width` x `height` pixels made here (no network).
func png(width: Int, height: Int) throws -> Data {
  let context = try #require(
    CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
  context.fill(CGRect(x: 0, y: 0, width: width, height: height))
  let image = try #require(context.makeImage())
  let data = NSMutableData()
  let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
  CGImageDestinationAddImage(destination, image, nil)
  #expect(CGImageDestinationFinalize(destination))
  return data as Data
}

/// Serves bytes by URL, refuses a body over the download's limit like the loader, and counts the downloads.
final class FakeDownloads: Sendable {
  private let state = Mutex<(bodies: [String: Data], asked: [String])>(([:], []))

  init(_ bodies: [String: Data] = [:]) {
    state.withLock { $0.bodies = bodies }
  }

  var asked: [String] { state.withLock { $0.asked } }

  func fetch(_ url: URL, _ maximumSize: Int) -> Data? {
    if case .bytes(let data) = download(url, maximumSize) { data } else { nil }
  }

  /// As the app's loader answers: the bytes, too large, or failed (an unknown URL).
  func download(_ url: URL, _ maximumSize: Int) -> ImageCache.Download {
    state.withLock {
      $0.asked.append(url.absoluteString)
      guard let body = $0.bodies[url.absoluteString] else { return .failed }
      return body.count <= maximumSize ? .bytes(body) : .tooLarge
    }
  }
}

func scratchDirectory() -> URL {
  FileManager.default.temporaryDirectory.appending(
    path: "resolver-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
}

@Suite(.timeLimit(.minutes(1)))
struct ImageCacheTests {
  static let sizes: [ImageUse: Int] = [.avatar: 20, .media: 100, .mediaCell: 80, .emoji: 10, .preview: 30]
  static let avatar = "https://img.example.com/a.png"

  @Test func aPictureIsDownloadedOnceThenServedFromMemoryAtItsUsesSize() async throws {
    let downloads = FakeDownloads([Self.avatar: try png(width: 200, height: 100)])
    let cache = ImageCache(pixelSizes: Self.sizes, directory: nil) { downloads.fetch($0, $1) }
    #expect(cache.image(Self.avatar, .avatar) == nil)
    #expect(await cache.load(Self.avatar, .avatar))
    #expect(await cache.load(Self.avatar, .avatar))
    #expect(downloads.asked == [Self.avatar])
    let image = try #require(cache.image(Self.avatar, .avatar))
    #expect(image.pixelWidth == 40 && image.pixelHeight == 20)
    // Keyed by what it draws: the same URL as media is another thumbnail.
    #expect(cache.image(Self.avatar, .media) == nil)
  }

  /// An avatar and a link preview picture fill a square box, so their shorter side covers it; a custom emoji shows
  /// whole, a media box takes the image's aspect and a grid cell's picture fits too, so they fit their longer side.
  @Test func eachUseIsDecodedForHowItsBoxDrawsIt() async throws {
    let downloads = FakeDownloads([Self.avatar: try png(width: 400, height: 200)])
    let cache = ImageCache(pixelSizes: Self.sizes, directory: nil) { downloads.fetch($0, $1) }
    let expected: [ImageUse: (width: Int, height: Int)] = [
      .avatar: (40, 20), .preview: (60, 30), .emoji: (10, 5), .media: (100, 50), .mediaCell: (80, 40),
    ]
    for use in [ImageUse.avatar, .preview, .emoji, .media, .mediaCell] {
      #expect(await cache.load(Self.avatar, use))
      let image = try #require(cache.image(Self.avatar, use))
      #expect(image.pixelWidth == expected[use]?.width && image.pixelHeight == expected[use]?.height, "\(use)")
    }
  }

  /// Avatars and emoji load without a tap in mobile data mode, so their downloads are capped far below a media
  /// picture's, an emoji's (drawn the size of a glyph) below an avatar's.
  @Test func anAvatarDownloadsAtMostOneMebibyteAndAnEmojiAQuarterOfOne() async throws {
    let large = try png(width: 40, height: 40) + Data(count: 1 << 20)
    let medium = "https://img.example.com/m.png"
    let downloads = FakeDownloads([Self.avatar: large, medium: try png(width: 40, height: 40) + Data(count: 300 << 10)])
    let cache = ImageCache(pixelSizes: Self.sizes, directory: nil) { downloads.download($0, $1) }
    #expect(await cache.loadOutcome(Self.avatar, .avatar) == .refused)
    #expect(await cache.loadOutcome(Self.avatar, .emoji) == .refused)
    #expect(await cache.load(Self.avatar, .media))
    #expect(await cache.load(medium, .avatar))
    #expect(await cache.loadOutcome(medium, .emoji) == .refused)
    #expect(ImageCache.maximumDownload(.avatar) == 1 << 20 && ImageCache.maximumDownload(.emoji) == 256 << 10)
    #expect(ImageCache.maximumDownload(.preview) == PublicImageLoader.maximumSize)
  }

  /// A download that failed may work later; one too large for its use, or bytes that are not a picture, will not.
  @Test func aLoadSaysWhetherAskingAgainCouldHelp() async throws {
    let picture = try png(width: 40, height: 40)
    let html = "https://img.example.com/page.png"
    let downloads = FakeDownloads([Self.avatar: picture, html: Data("<html>".utf8)])
    let cache = ImageCache(pixelSizes: Self.sizes, directory: nil) { downloads.download($0, $1) }
    #expect(await cache.loadOutcome(Self.avatar, .avatar) == .ready(downloaded: picture.count))
    #expect(await cache.loadOutcome(Self.avatar, .avatar) == .ready(downloaded: 0))
    #expect(await cache.loadOutcome(html, .avatar) == .refused)
    #expect(await cache.loadOutcome("https://img.example.com/missing.png", .avatar) == .failed)
    #expect(await cache.loadOutcome("http://img.example.com/a.png", .avatar) == .refused)
  }

  @Test func theDiskServesANewCacheWithoutADownload() async throws {
    let directory = scratchDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let downloads = FakeDownloads([Self.avatar: try png(width: 40, height: 40)])
    let first = ImageCache(pixelSizes: Self.sizes, directory: directory) { downloads.fetch($0, $1) }
    #expect(await first.load(Self.avatar, .avatar))
    let second = ImageCache(pixelSizes: Self.sizes, directory: directory) { downloads.fetch($0, $1) }
    #expect(await second.load(Self.avatar, .media))
    #expect(downloads.asked == [Self.avatar])
  }

  @Test func bytesThatAreNotAPictureAreNeitherKeptNorWritten() async throws {
    let directory = scratchDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let downloads = FakeDownloads([Self.avatar: Data("<html>".utf8)])
    let cache = ImageCache(pixelSizes: Self.sizes, directory: directory) { downloads.fetch($0, $1) }
    #expect(await !cache.load(Self.avatar, .avatar))
    let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    #expect(files.isEmpty)
  }

  @Test func aURLTheLoaderWouldRefuseIsNeverAsked() async throws {
    let downloads = FakeDownloads()
    let cache = ImageCache(pixelSizes: Self.sizes, directory: nil) { downloads.fetch($0, $1) }
    for url in ["http://img.example.com/a.png", "https://127.0.0.1/a.png", "https://localhost/a.png", "not a url"] {
      #expect(await !cache.load(url, .avatar), "\(url)")
    }
    #expect(downloads.asked.isEmpty)
  }

  @Test func memoryIsBoundedLeastRecentlyUsedFirst() {
    var lru = CostLRU<String, Int>(capacity: 10)
    lru.insert(1, for: "a", cost: 4)
    lru.insert(2, for: "b", cost: 4)
    _ = lru.value(for: "a")
    lru.insert(3, for: "c", cost: 4)
    #expect(lru.value(for: "b") == nil)
    #expect(lru.value(for: "a") == 1 && lru.value(for: "c") == 3)
    #expect(lru.totalCost == 8)
  }

  @Test func theDiskIsTrimmedOldestUsedFirst() async throws {
    let directory = scratchDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let disk = ImageDiskCache(directory: directory, capacity: 1000)
    await disk.store(Data(count: 400), for: "https://img.example.com/1")
    await disk.store(Data(count: 400), for: "https://img.example.com/2")
    // Used later than the first (file dates have a coarse resolution, so set them).
    let manager = FileManager.default
    try manager.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 1)],
      ofItemAtPath: directory.appending(path: ImageDiskCache.fileName("https://img.example.com/1")).path)
    await disk.store(Data(count: 400), for: "https://img.example.com/3")
    #expect(await disk.data(for: "https://img.example.com/1") == nil)
    #expect(await disk.data(for: "https://img.example.com/3")?.count == 400)
  }
}

struct LinkPreviewLoaderTests {
  static let page = "https://example.com/page"

  static func loader(_ answer: Result<HTTPSResource, HTTPSLoadError>) -> LinkPreviewLoader {
    LinkPreviewLoader { _ throws(HTTPSLoadError) in try answer.get() }
  }

  @Test func anHTMLPageGivesItsOpenGraphPreview() async {
    let html = #"<head><meta property="og:title" content="Title"><meta property="og:image" content="/i.png"></head>"#
    let loader = Self.loader(.success(HTTPSResource(body: Data(html.utf8), mediaType: "text/html")))
    #expect(
      await loader.preview(Self.page) == .read(LinkPreview(title: "Title", image: "https://example.com/i.png")))
  }

  @Test func whatIsNotHTMLHasNoPreview() async {
    let loader = Self.loader(.success(HTTPSResource(body: Data("<title>x</title>".utf8), mediaType: "image/png")))
    #expect(await loader.preview(Self.page) == .read(nil))
    #expect(await Self.loader(.failure(.network)).preview("http://example.com/page") == .read(nil))
  }

  @Test func onlyAMissingAnswerIsAskedAgain() async {
    for error in [HTTPSLoadError.network, .timedOut, .status(503), .status(429)] {
      #expect(await Self.loader(.failure(error)).preview(Self.page) == .failed, "\(error)")
    }
    for error in [HTTPSLoadError.redirectRefused, .notAPublicHost, .status(404), .tooLarge, .notHTTPS] {
      #expect(await Self.loader(.failure(error)).preview(Self.page) == .read(nil), "\(error)")
    }
  }
}

struct NIP05CheckTests {
  static let author = TestSigner(label: "nip05-check-author").publicKey
  static let other = TestSigner(label: "nip05-check-other").publicKey
  static let address = NIP05Address.valid("alice@example.com")

  @Test func onlyADocumentNamingTheAuthorVerifies() {
    let named = NIP05Resolution(address: Self.address, publicKey: Self.author, relays: [])
    let otherKey = NIP05Resolution(address: Self.address, publicKey: Self.other, relays: [])
    #expect(NIP05Check.verdict(for: Self.author, .success(named)) == .verified)
    #expect(NIP05Check.verdict(for: Self.author, .success(otherKey)) == .notVerified)
    for error in [NIP05LookupError.nameNotFound, .redirectRefused, .notAPublicHost, .status(404), .invalidDocument("")]
    {
      #expect(NIP05Check.verdict(for: Self.author, .failure(error)) == .notVerified, "\(error)")
    }
    for error in [NIP05LookupError.network, .timedOut, .status(500)] {
      #expect(NIP05Check.verdict(for: Self.author, .failure(error)) == nil, "\(error)")
    }
  }
}

/// Answers NIP-05 lookups from a table and counts them.
final class TableNIP05: NIP05Resolving, Sendable {
  private let table: [NIP05Address: PublicKey]
  private let count = Mutex(0)

  init(_ table: [NIP05Address: PublicKey]) {
    self.table = table
  }

  var lookups: Int { count.withLock { $0 } }

  func resolve(_ address: NIP05Address) async throws(NIP05LookupError) -> NIP05Resolution {
    count.withLock { $0 += 1 }
    guard let key = table[address] else { throw .nameNotFound }
    return NIP05Resolution(address: address, publicKey: key, relays: [])
  }
}

@Suite(.timeLimit(.minutes(1)))
struct ResolversShellTests {
  static let author = TestSigner(label: "resolvers-author").publicKey
  static let address = NIP05Address.valid("alice@example.com")
  static let avatar = "https://img.example.com/a.png"

  static func environment(
    nip05: TableNIP05, downloads: FakeDownloads, memory: ResolverMemory = ResolverMemory(),
    previews: LinkPreviewLoader = LinkPreviewLoader { _ throws(HTTPSLoadError) in throw .network },
    lookUp: @escaping @Sendable ([PublicKey]) async -> Set<PublicKey> = { _ in [] },
    now: @escaping @Sendable () -> Instant = { .seconds(1000) }
  ) -> Resolvers.Environment {
    Resolvers.Environment(
      lookUpProfiles: lookUp, nip05: nip05,
      images: ImageCache(pixelSizes: [.avatar: 20], directory: nil) { downloads.download($0, $1) },
      previews: previews, memory: memory, now: now)
  }

  /// Collects results until `count` arrived.
  static func collect(_ stream: AsyncStream<[ResolveResult]>, count: Int) async -> [ResolveResult] {
    var all: [ResolveResult] = []
    for await batch in stream {
      all += batch
      if all.count >= count { break }
    }
    return all
  }

  @Test func theJobsOfAWindowBringTheirResults() async throws {
    let nip05 = TableNIP05([Self.address: Self.author])
    let downloads = FakeDownloads([Self.avatar: try png(width: 40, height: 40)])
    let resolvers = Resolvers(environment: Self.environment(nip05: nip05, downloads: downloads))
    let stream = await resolvers.results()
    await resolvers.send(
      .window(visible: [.nip05(Self.author, address: Self.address), .image(Self.avatar, .avatar)], ahead: []))
    let results = await Self.collect(stream, count: 2)
    #expect(Set(results) == [.nip05(Self.author, Self.address, .verified), .image(Self.avatar, .avatar)])
  }

  /// In mobile data mode the picture of a link preview waits for a tap, and its card offers only one: the tap on the
  /// card asks for the picture too.
  @Test func aTappedPreviewInMobileDataModeLoadsItsPicture() async throws {
    let page = "https://example.com/page"
    let picture = "https://img.example.com/p.png"
    let html = #"<meta property="og:title" content="T"><meta property="og:image" content="\#(picture)">"#
    let previews = LinkPreviewLoader { _ throws(HTTPSLoadError) in
      HTTPSResource(body: Data(html.utf8), mediaType: "text/html")
    }
    let downloads = FakeDownloads([picture: try png(width: 40, height: 40)])
    let resolvers = Resolvers(
      environment: Self.environment(nip05: TableNIP05([:]), downloads: downloads, previews: previews))
    let stream = await resolvers.results()
    await resolvers.send(.mobileData(true))
    await resolvers.send(.window(visible: [.preview(page)], ahead: []))
    #expect(await resolvers.scheduler.running.isEmpty)
    await resolvers.send(.tapped(.preview(page)))
    let preview = LinkPreview(title: "T", image: picture)
    #expect(await Self.collect(stream, count: 2) == [.preview(page, preview), .image(picture, .preview)])
    // A preview read without a tap leaves its picture to the window.
    #expect(Resolvers.picturesOfTappedPreviews([.preview(page, preview)], allowed: []).isEmpty)
  }

  @Test func aKnownVerdictIsNotAskedAgainWhileItHolds() async throws {
    let nip05 = TableNIP05([Self.address: Self.author])
    let memory = ResolverMemory()
    for _ in 0..<2 {
      let resolvers = Resolvers(environment: Self.environment(nip05: nip05, downloads: FakeDownloads(), memory: memory))
      let stream = await resolvers.results()
      await resolvers.send(.window(visible: [.nip05(Self.author, address: Self.address)], ahead: []))
      #expect(await Self.collect(stream, count: 1) == [.nip05(Self.author, Self.address, .verified)])
    }
    #expect(nip05.lookups == 1)
  }

  @Test func profilesAreLookedUpInBatchesThroughTheSync() async throws {
    let asked = Mutex<[[PublicKey]]>([])
    let resolvers = Resolvers(
      environment: Self.environment(nip05: TableNIP05([:]), downloads: FakeDownloads()) { authors in
        asked.withLock { $0.append(authors) }
        return Set(authors)
      })
    await resolvers.send(.window(visible: [.profile(Self.author)], ahead: []))
    await resolvers.jobsEnded()
    #expect(asked.withLock { $0 } == [[Self.author]])
    #expect(await resolvers.scheduler.profileBatches.isEmpty)
  }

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
    await resolvers.send(.mobileData(true))
    await resolvers.send(window)
    await resolvers.jobsEnded()
    #expect(downloads.asked == [emoji, emoji])
  }

  /// In mobile data mode a timeline downloads avatars and emoji up to its budget; past it they are refused without a
  /// download until the mode changes, while a tapped media picture, which the budget does not cover, still loads.
  @Test func pastTheMobileDataBudgetAvatarsAndEmojiWaitForTheModeToChange() async throws {
    let first = "https://img.example.com/1.png"
    let second = "https://img.example.com/2.png"
    let media = "https://img.example.com/m.png"
    let picture = try png(width: 40, height: 40)
    let downloads = FakeDownloads([first: picture, second: picture, media: picture])
    let resolvers = Resolvers(
      environment: Self.environment(nip05: TableNIP05([:]), downloads: downloads),
      mobileDataPictureBudget: picture.count)
    await resolvers.send(.mobileData(true))
    await resolvers.send(.window(visible: [.image(first, .avatar)], ahead: []))
    await resolvers.jobsEnded()
    #expect(await resolvers.mobileDataDownloaded == picture.count)
    await resolvers.send(.window(visible: [.image(second, .emoji), .image(media, .media)], ahead: []))
    await resolvers.send(.tapped(.image(media, .media)))
    await resolvers.jobsEnded()
    #expect(downloads.asked == [first, media])
    #expect(await resolvers.scheduler.refused == [.image(second, .emoji)])
    await resolvers.send(.mobileData(false))
    await resolvers.send(.window(visible: [.image(second, .emoji)], ahead: []))
    await resolvers.jobsEnded()
    #expect(downloads.asked == [first, media, second])
    #expect(await resolvers.mobileDataDownloaded == picture.count)
  }

  @Test func nothingIsSentAfterStop() async throws {
    let resolvers = Resolvers(environment: Self.environment(nip05: TableNIP05([:]), downloads: FakeDownloads()))
    let stream = await resolvers.results()
    await resolvers.stop()
    await resolvers.send(.window(visible: [.image(Self.avatar, .avatar)], ahead: []))
    var batches = 0
    for await _ in stream { batches += 1 }
    #expect(batches == 0)
    #expect(await resolvers.scheduler.running.isEmpty)
  }
}
