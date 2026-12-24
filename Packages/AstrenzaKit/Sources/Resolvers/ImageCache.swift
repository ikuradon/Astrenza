import CryptoKit
import Foundation
import HTTPFetch
import NostrKit
import ResolverCore
import Synchronization

/// Pictures for the timeline (decision 0002, "Resolvers"): decoded thumbnails in memory, the downloaded bytes on disk,
/// both bounded, every download through the public loader (`PublicHTTPSLoader`). No store table: the store holds
/// events, and a picture is a cache that may be dropped at any time.
///
/// - Memory: thumbnails keyed by what they draw, the URL and the use (each use has its own pixel size), evicted least
///   recently used past `memoryCapacity` bytes of decoded pixels. A row reads them synchronously while it draws.
/// - Disk: the downloaded bytes in the app's caches directory (`ResolverImages`, which the system may purge and which
///   is not backed up), one file per URL named by its SHA-256, trimmed to 80 % of `diskCapacity` past it, oldest used
///   first. Bytes that do not decode are never written.
/// - The full screen shows a larger decode of those bytes (`full(_:)`), which the cache does not keep.
public final class ImageCache: Sendable {
  /// What a thumbnail draws. A person's planet has a kind of its own: a profile names any string as its picture, and none
  /// may reach somebody's planet.
  enum Key: Hashable {
    case picture(String, ImageUse)
    case planet(PublicKey)
  }

  /// Bytes of decoded pixels kept in memory.
  public let memoryCapacity: Int
  private let pixelSizes: [ImageUse: Int]
  private let memory: Mutex<CostLRU<Key, DecodedImage>>
  private let disk: ImageDiskCache?
  private let fetch: @Sendable (URL, _ maximumSize: Int) async -> Download
  private let ended: @Sendable (String, ImageUse, Outcome) -> Void
  private let fullDecoder = FullPictureDecoder()

  /// What a download brought.
  public enum Download: Sendable {
    case bytes(Data)
    /// Not now (no connection, a timeout, a status): it may work later.
    case failed
    /// Larger than `maximumSize`: it will be again.
    case tooLarge
  }

  /// How a load ended.
  public enum Outcome: Hashable, Sendable {
    /// The thumbnail is in memory.
    case ready
    /// Not now: it may load later.
    case failed
    /// Never as it is: not a loadable URL, larger than its use's `maximumDownload(_:)`, or bytes that are not a
    /// picture.
    case refused
    /// Neither memory nor the disk holds it, and the load was not to download it.
    case notCached
  }

  /// `pixelSizes`: the side of each use's box, in pixels (`decode(_:_:side:)` says how it sizes the thumbnail).
  /// `directory`: the disk cache, or none.
  /// `ended`: hears how every load ended, but not one that was cut off.
  /// `download`: the downloaded bytes of a URL, at most `maximumSize` of them, or why there are none.
  public init(
    pixelSizes: [ImageUse: Int], directory: URL?, memoryCapacity: Int = 48 << 20, diskCapacity: Int = 100 << 20,
    ended: @escaping @Sendable (String, ImageUse, Outcome) -> Void = { _, _, _ in },
    download: @escaping @Sendable (URL, _ maximumSize: Int) async -> Download
  ) {
    self.pixelSizes = pixelSizes
    self.memoryCapacity = memoryCapacity
    memory = Mutex(CostLRU(capacity: memoryCapacity))
    disk = directory.map { ImageDiskCache(directory: $0, capacity: diskCapacity) }
    fetch = download
    self.ended = ended
  }

  /// As `init(pixelSizes:directory:memoryCapacity:diskCapacity:download:)`, with `fetch` giving the bytes or `nil` when
  /// the download failed, for any reason.
  public convenience init(
    pixelSizes: [ImageUse: Int], directory: URL?, memoryCapacity: Int = 48 << 20, diskCapacity: Int = 100 << 20,
    fetch: @escaping @Sendable (URL, _ maximumSize: Int) async -> Data?
  ) {
    self.init(
      pixelSizes: pixelSizes, directory: directory, memoryCapacity: memoryCapacity, diskCapacity: diskCapacity
    ) { url, maximumSize in
      await fetch(url, maximumSize).map(Download.bytes) ?? .failed
    }
  }

  /// The cache the app uses: downloads through `loader` (images only, `maximumDownload(_:)` at most), the disk cache in
  /// the caches directory.
  public static func standard(
    loader: PublicHTTPSLoader, pixelSizes: [ImageUse: Int],
    ended: @escaping @Sendable (String, ImageUse, Outcome) -> Void
  ) -> ImageCache {
    let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
      .appending(path: "ResolverImages", directoryHint: .isDirectory)
    return ImageCache(pixelSizes: pixelSizes, directory: directory, ended: ended) { (url, maximumSize) -> Download in
      do {
        return .bytes(
          try await loader.load(
            url, accept: "image/*", maximumSize: maximumSize, redirects: PublicHTTPSLoader.pictureRedirects
          ).body)
      } catch HTTPSLoadError.tooLarge {
        return .tooLarge
      } catch {
        return .failed
      }
    }
  }

  /// The largest download for a picture of `use`. An avatar and a custom emoji become small thumbnails, so an avatar
  /// gets 4 MiB (many people's avatar is the photo as their phone took it, over 1 MiB) and an emoji, drawn the size of a
  /// glyph, 256 KiB; a media or link preview picture gets the image loader's 8 MiB.
  public static func maximumDownload(_ use: ImageUse) -> Int {
    switch use {
    case .avatar: 4 << 20
    case .emoji: 256 << 10
    case .media, .mediaCell, .preview: PublicImageLoader.maximumSize
    }
  }

  /// The thumbnail in memory, if it is there.
  public func image(_ url: String, _ use: ImageUse) -> DecodedImage? { image(.picture(url, use)) }

  func image(_ key: Key) -> DecodedImage? { memory.withLock { $0.value(for: key) } }

  /// Makes the thumbnail ready in memory: from memory, else from disk, else downloaded. False when it cannot be had
  /// (not a loadable URL, the download failed, or the bytes are not an image).
  public func load(_ url: String, _ use: ImageUse) async -> Bool {
    if case .ready = await loadOutcome(url, use) { true } else { false }
  }

  /// As `load(_:_:)`, saying how it ended. `mayDownload` false: from memory or the disk only (mobile data mode before a
  /// tap, R7).
  public func loadOutcome(_ url: String, _ use: ImageUse, mayDownload: Bool = true) async -> Outcome {
    let outcome = await outcome(url, use, mayDownload: mayDownload)
    if !Task.isCancelled { ended(url, use, outcome) }
    return outcome
  }

  private func outcome(_ url: String, _ use: ImageUse, mayDownload: Bool) async -> Outcome {
    let key = Key.picture(url, use)
    if image(key) != nil { return .ready }
    guard let parsed = URL(string: url), let loadable = PublicHTTPSLoader.loadableURL(parsed) else { return .refused }
    let size = pixelSizes[use] ?? 256
    if let data = await disk?.data(for: url), let image = Self.decode(data, use, side: size) {
      keep(image, key)
      return .ready
    }
    guard mayDownload else { return .notCached }
    switch await fetch(loadable, Self.maximumDownload(use)) {
    case .failed: return .failed
    case .tooLarge: return .refused
    case .bytes(let data):
      guard let image = Self.decode(data, use, side: size) else { return .refused }
      await disk?.store(data, for: url)
      keep(image, key)
      return .ready
    }
  }

  /// The thumbnail of `data` for `use`. An avatar fills a circle (`scaledToFill`), so its shorter side covers the box
  /// (`ImageThumbnail.decode(_:filling:)`); fitting the longer side instead would leave the fill to scale it up. A
  /// custom emoji shows whole, a media box takes the image's own aspect when the post gives it (`imeta dim`), and a
  /// link preview's picture shows at its own aspect (its size is announced from this thumbnail), so they fit their
  /// longer side into the box, which also keeps a wide thumbnail at the box's width rather than several times it. A
  /// grid cell's picture fits too: filling its cell would make a panorama several times the cell's width.
  static func decode(_ data: Data, _ use: ImageUse, side: Int) -> DecodedImage? {
    switch use {
    case .avatar: ImageThumbnail.decode(data, filling: side)
    case .emoji, .media, .mediaCell, .preview: ImageThumbnail.decode(data, maximumPixelSize: side)
    }
  }

  /// The picture at `url` for the full screen, from the file on the disk, its longer side at most
  /// `FullPictureDecoder.side` pixels. Nil when the disk has no such file: nothing is downloaded, `load(_:_:)` brings the
  /// file with a thumbnail. Whoever shows it holds it: one can be larger than every thumbnail in memory together.
  public func full(_ url: String) async -> DecodedImage? {
    guard let data = await disk?.data(for: url) else { return nil }
    return await fullDecoder.decode(data)
  }

  /// Puts a decoded thumbnail in memory as the picture of `url` for `use` (pictures made on the device: tests, the
  /// synthetic timelines).
  public func keep(_ image: DecodedImage, for url: String, _ use: ImageUse) {
    keep(image, .picture(url, use))
  }

  /// Keeps on the disk the bytes this device put at `url` itself, so they are not downloaded to be shown.
  public func store(_ data: Data, for url: String) async { await disk?.store(data, for: url) }

  func keep(_ image: DecodedImage, _ key: Key) {
    let cost = max(1, image.pixelWidth * image.pixelHeight * 4)
    memory.withLock { $0.insert(image, for: key, cost: cost) }
  }
}

/// Decodes for the full screen, one picture after the other: it can take 64 MB, and paging fast asks for many. One that
/// was paged away before its turn is left out.
actor FullPictureDecoder {
  /// More than any iPhone's screen has.
  static let side = 4_096

  func decode(_ data: Data) -> DecodedImage? {
    Task.isCancelled ? nil : ImageThumbnail.decode(data, maximumPixelSize: Self.side)
  }
}

/// A least-recently-used map bounded by the total cost of its values.
struct CostLRU<Key: Hashable, Value> {
  let capacity: Int
  private struct Entry {
    let value: Value
    let cost: Int
    var used: Int
  }

  private var entries: [Key: Entry] = [:]
  private var clock = 0
  private(set) var totalCost = 0

  init(capacity: Int) {
    self.capacity = capacity
  }

  var count: Int { entries.count }

  mutating func value(for key: Key) -> Value? {
    guard let entry = entries[key] else { return nil }
    clock += 1
    entries[key]?.used = clock
    return entry.value
  }

  mutating func insert(_ value: Value, for key: Key, cost: Int) {
    if let old = entries.removeValue(forKey: key) { totalCost -= old.cost }
    clock += 1
    entries[key] = Entry(value: value, cost: cost, used: clock)
    totalCost += cost
    while totalCost > capacity, entries.count > 1 {
      guard let oldest = entries.min(by: { $0.value.used < $1.value.used }) else { break }
      entries[oldest.key] = nil
      totalCost -= oldest.value.cost
    }
  }
}

/// The downloaded bytes of pictures, one file per URL, trimmed by last use.
actor ImageDiskCache {
  let directory: URL
  let capacity: Int
  /// The bytes in the directory, once counted.
  private var total: Int?

  init(directory: URL, capacity: Int) {
    self.directory = directory
    self.capacity = capacity
  }

  static func fileName(_ url: String) -> String {
    SHA256.hash(data: Data(url.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  func data(for url: String) -> Data? {
    let file = directory.appending(path: Self.fileName(url))
    guard let data = try? Data(contentsOf: file) else { return nil }
    try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
    return data
  }

  func store(_ data: Data, for url: String) {
    let manager = FileManager.default
    try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appending(path: Self.fileName(url))
    let previous = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    guard (try? data.write(to: file, options: .atomic)) != nil else { return }
    total = (total ?? countBytes()) - previous + data.count
    if let total, total > capacity { trim() }
  }

  private func countBytes() -> Int {
    files().reduce(0) { $0 + $1.size }
  }

  private struct File {
    let url: URL
    let size: Int
    let date: Date
  }

  private func files() -> [File] {
    let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
    let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? []
    return urls.compactMap { url in
      guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
      return File(url: url, size: values.fileSize ?? 0, date: values.contentModificationDate ?? .distantPast)
    }
  }

  /// Deletes the least recently used files until the directory holds at most 80 % of the capacity.
  private func trim() {
    var remaining = countBytes()
    let target = capacity / 5 * 4
    for file in files().sorted(by: { ($0.date, $0.url.lastPathComponent) < ($1.date, $1.url.lastPathComponent) }) {
      guard remaining > target else { break }
      if (try? FileManager.default.removeItem(at: file.url)) != nil { remaining -= file.size }
    }
    total = remaining
  }
}
