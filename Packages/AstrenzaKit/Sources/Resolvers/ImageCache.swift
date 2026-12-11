import CryptoKit
import Foundation
import HTTPFetch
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
public final class ImageCache: Sendable {
  public struct Key: Hashable, Sendable {
    public let url: String
    public let use: ImageUse
  }

  /// Bytes of decoded pixels kept in memory.
  public let memoryCapacity: Int
  private let pixelSizes: [ImageUse: Int]
  private let memory: Mutex<CostLRU<Key, DecodedImage>>
  private let disk: ImageDiskCache?
  private let fetch: @Sendable (URL, _ maximumSize: Int) async -> Data?

  /// `pixelSizes`: the side of each use's box, in pixels (`decode(_:_:side:)` says how it sizes the thumbnail).
  /// `directory`: the disk cache, or none.
  /// `fetch`: the downloaded bytes of a URL, at most `maximumSize` of them, or `nil` when the download failed.
  public init(
    pixelSizes: [ImageUse: Int], directory: URL?, memoryCapacity: Int = 48 << 20, diskCapacity: Int = 100 << 20,
    fetch: @escaping @Sendable (URL, _ maximumSize: Int) async -> Data?
  ) {
    self.pixelSizes = pixelSizes
    self.memoryCapacity = memoryCapacity
    memory = Mutex(CostLRU(capacity: memoryCapacity))
    disk = directory.map { ImageDiskCache(directory: $0, capacity: diskCapacity) }
    self.fetch = fetch
  }

  /// The cache the app uses: downloads through `loader` (images only, `maximumDownload(_:)` at most), the disk cache in
  /// the caches directory.
  public static func standard(loader: PublicHTTPSLoader, pixelSizes: [ImageUse: Int]) -> ImageCache {
    let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
      .appending(path: "ResolverImages", directoryHint: .isDirectory)
    return ImageCache(pixelSizes: pixelSizes, directory: directory) { url, maximumSize in
      try? await loader.load(url, accept: "image/*", maximumSize: maximumSize).body
    }
  }

  /// The largest download for a picture of `use`. An avatar and a custom emoji load in mobile data mode too, without a
  /// tap, and become small thumbnails, so they get 1 MiB; a media or link preview picture, which waits for a tap there,
  /// gets the image loader's 8 MiB.
  public static func maximumDownload(_ use: ImageUse) -> Int {
    switch use {
    case .avatar, .emoji: 1 << 20
    case .media, .mediaCell, .preview: PublicImageLoader.maximumSize
    }
  }

  /// The thumbnail in memory, if it is there.
  public func image(_ url: String, _ use: ImageUse) -> DecodedImage? {
    memory.withLock { $0.value(for: Key(url: url, use: use)) }
  }

  /// Makes the thumbnail ready in memory: from memory, else from disk, else downloaded. False when it cannot be had
  /// (not a loadable URL, the download failed, or the bytes are not an image).
  public func load(_ url: String, _ use: ImageUse) async -> Bool {
    let key = Key(url: url, use: use)
    if memory.withLock({ $0.value(for: key) }) != nil { return true }
    guard let parsed = URL(string: url), let loadable = PublicHTTPSLoader.loadableURL(parsed) else { return false }
    let size = pixelSizes[use] ?? 256
    if let data = await disk?.data(for: url), let image = Self.decode(data, use, side: size) {
      keep(image, key)
      return true
    }
    guard let data = await fetch(loadable, Self.maximumDownload(use)), let image = Self.decode(data, use, side: size)
    else {
      return false
    }
    await disk?.store(data, for: url)
    keep(image, key)
    return true
  }

  /// The thumbnail of `data` for `use`. An avatar and a link preview picture fill a square box (`scaledToFill`), so
  /// their shorter side covers it (`ImageThumbnail.decode(_:filling:)`); fitting the longer side instead would leave
  /// the fill to scale them up. A custom emoji shows whole, and a media box takes the image's own aspect when the post
  /// gives it (`imeta dim`), so both fit their longer side into the box, which also keeps a wide media thumbnail at
  /// the box's width rather than several times it. A grid cell's picture fits too: filling its cell would make a
  /// panorama several times the cell's width.
  static func decode(_ data: Data, _ use: ImageUse, side: Int) -> DecodedImage? {
    switch use {
    case .avatar, .preview: ImageThumbnail.decode(data, filling: side)
    case .emoji, .media, .mediaCell: ImageThumbnail.decode(data, maximumPixelSize: side)
    }
  }

  /// Puts a decoded thumbnail in memory as the picture of `url` for `use` (pictures made on the device: tests, the
  /// synthetic timelines).
  public func keep(_ image: DecodedImage, for url: String, _ use: ImageUse) {
    keep(image, Key(url: url, use: use))
  }

  private func keep(_ image: DecodedImage, _ key: Key) {
    let cost = max(1, image.pixelWidth * image.pixelHeight * 4)
    memory.withLock { $0.insert(image, for: key, cost: cost) }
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
