import Foundation
import HTTPFetch
import MediaServerCore
import NostrKit
import ResolverCore
import Synchronization

/// Pictures for the timeline (decision 0002, "Resolvers"): decoded thumbnails in memory, the downloaded bytes on disk,
/// both bounded, every download through the public loader (`PublicHTTPSLoader`), from the picture's own site or by the
/// route of the account that asks (`PictureRoute`). No store table: the store holds events, and a picture is a cache
/// that may be dropped at any time.
///
/// - Memory: thumbnails keyed by what they draw, the URL and the use (each use has its own pixel size), evicted least
///   recently used past `memoryCapacity` bytes of decoded pixels. A row reads them synchronously while it draws.
/// - Disk: the downloaded bytes in the app's caches directory (`ResolverImages`, which the system may purge and which
///   is not backed up), a file per URL named by its SHA-256, trimmed to 80 % of `PictureLimits.capacity` past it, oldest
///   used first. Bytes that do not decode are never written. A small copy from a preview server is a file of another kind,
///   with the original's size (`SmallCopy`), and never taken for the original.
/// - Both are kept under the picture's own address, whoever handed it over: without the server, after a relaunch and
///   offline the same pictures are there.
/// - The full screen shows a larger decode of the original (`full(_:)`, `original(_:)`), which the cache does not keep.
public final class ImageCache: Sendable {
  /// What a thumbnail draws. A person's planet and landscape have kinds of their own: a profile names any string as its
  /// picture, and none may reach what is drawn for somebody.
  enum Key: Hashable {
    case picture(String, ImageUse)
    case planet(PublicKey)
    case landscape(PublicKey)
  }

  /// A thumbnail in memory, and when its file was last marked as shown.
  private struct Held {
    let image: DecodedImage
    var markedAt: Date
  }

  /// Bytes of decoded pixels kept in memory.
  public let memoryCapacity: Int
  private let pixelSizes: [ImageUse: Int]
  private let memory: Mutex<CostLRU<Key, Held>>
  let disk: ImageDiskCache?
  private let fetch: @Sendable (URL, _ maximumSize: Int) async -> Download
  private let ended: @Sendable (String, ImageUse, Outcome) -> Void
  private let arriving: @Sendable (String, ImageUse) -> Arriving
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
    /// Never as it is: not a loadable URL, larger than its use's `maximumDownload(_:)` where no preview server may bring
    /// it, or bytes that are not a picture.
    case refused
    /// Neither memory nor the disk holds it, and the load was not to download it, or its route waits for a tap.
    case notCached
  }

  /// The original of a picture the user asked for, decoded for the full screen.
  public enum Original: Sendable {
    case ready(DecodedImage)
    /// It did not come, or is no picture.
    case failed
    /// Larger than `maximumOriginal`.
    case tooLarge
  }

  /// Hears how much of one load is there while it is downloaded, as a part of the whole, when the server said how large
  /// it is; nil: it ended, or was cut off.
  public typealias Arriving = @Sendable (Double?) -> Void

  /// `pixelSizes`: the side of each use's box, in pixels (`decode(_:_:side:)` says how it sizes the thumbnail).
  /// `directory`: the disk cache, or none.
  /// `ended`: hears how every load ended, but not one that was cut off. `arriving`: who hears of one load as it goes on.
  /// `download`: the bytes at a URL from its own site, at most `maximumSize` of them, or why there are none.
  public init(
    pixelSizes: [ImageUse: Int], directory: URL?, memoryCapacity: Int = 48 << 20,
    limits: PictureLimits = PictureLimits(capacity: 100 << 20),
    ended: @escaping @Sendable (String, ImageUse, Outcome) -> Void = { _, _, _ in },
    arriving: @escaping @Sendable (String, ImageUse) -> Arriving = { _, _ in { _ in } },
    download: @escaping @Sendable (URL, _ maximumSize: Int) async -> Download
  ) {
    self.pixelSizes = pixelSizes
    self.memoryCapacity = memoryCapacity
    memory = Mutex(CostLRU(capacity: memoryCapacity))
    disk = directory.map { ImageDiskCache(directory: $0, limits: limits) }
    fetch = download
    (self.ended, self.arriving) = (ended, arriving)
  }

  /// As `init(pixelSizes:directory:memoryCapacity:limits:ended:download:)`, with `fetch` giving the bytes or `nil` when
  /// the download failed, for any reason.
  public convenience init(
    pixelSizes: [ImageUse: Int], directory: URL?, memoryCapacity: Int = 48 << 20,
    limits: PictureLimits = PictureLimits(capacity: 100 << 20),
    fetch: @escaping @Sendable (URL, _ maximumSize: Int) async -> Data?
  ) {
    self.init(
      pixelSizes: pixelSizes, directory: directory, memoryCapacity: memoryCapacity, limits: limits
    ) { url, maximumSize in
      await fetch(url, maximumSize).map(Download.bytes) ?? .failed
    }
  }

  /// The cache the app uses: downloads through `loaders` (images only), the disk cache in the caches directory. The
  /// lists load `maximumDownload(_:)` at most; an original the user asks for may be larger, and take longer.
  public static func standard(
    loaders: (lists: PublicHTTPSLoader, originals: PublicHTTPSLoader), pixelSizes: [ImageUse: Int],
    limits: PictureLimits,
    ended: @escaping @Sendable (String, ImageUse, Outcome) -> Void,
    arriving: @escaping @Sendable (String, ImageUse) -> Arriving
  ) -> ImageCache {
    let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
      .appending(path: "ResolverImages", directoryHint: .isDirectory)
    return ImageCache(pixelSizes: pixelSizes, directory: directory, limits: limits, ended: ended, arriving: arriving) {
      (url, maximumSize) -> Download in
      do {
        return .bytes(
          try await (maximumSize > PublicImageLoader.maximumSize ? loaders.originals : loaders.lists).load(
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

  /// The most the original of a picture may have that the user asked for, by opening or keeping it: as much as a
  /// preview server takes.
  public static let maximumOriginal = 20 << 20

  /// The largest small copy a preview server may send for `use`: much more than it needs.
  static func maximumCopy(_ use: ImageUse) -> Int { min(maximumDownload(use), 2 << 20) }

  /// The thumbnail in memory, if it is there.
  public func image(_ url: String, _ use: ImageUse) -> DecodedImage? { image(.picture(url, use)) }

  /// Nobody reads the file of a picture that stays in memory, and it would go as one that was not shown for long: once a
  /// day it is marked, not for every row that draws it.
  func image(_ key: Key, now: Date = Date()) -> DecodedImage? {
    let (image, isDue) = memory.withLock { memory -> (DecodedImage?, Bool) in
      guard var held = memory.value(for: key) else { return (nil, false) }
      guard now.timeIntervalSince(held.markedAt) > 86_400 else { return (held.image, false) }
      held.markedAt = now
      memory.replace(held, for: key)
      return (held.image, true)
    }
    if isDue, let disk, case .picture(let url, _) = key {
      Task(priority: .utility) { await disk.wasShown(url, at: now) }
    }
    return image
  }

  /// Makes the thumbnail ready in memory: from memory, else from disk, else downloaded. False when it cannot be had
  /// (not a loadable URL, the download failed, or the bytes are not an image).
  public func load(_ url: String, _ use: ImageUse) async -> Bool {
    if case .ready = await loadOutcome(url, use) { true } else { false }
  }

  /// As `load(_:_:)`, saying how it ended. `mayDownload` false: from memory or the disk only (mobile data mode before a
  /// tap, R7). `route`: how the pictures of the account that asks come here; nil: from their own sites. `tapped`: the
  /// user asked for this picture. What is on the device is shown without asking anybody. `arriving`: who hears of this
  /// load in place of the cache's.
  public func loadOutcome(
    _ url: String, _ use: ImageUse, by route: PictureRoute? = nil, mayDownload: Bool = true, tapped: Bool = false,
    arriving: Arriving? = nil
  ) async -> Outcome {
    let sources = mayDownload ? route?.sources(tapped: tapped) ?? [.site] : []
    let hears = arriving ?? self.arriving(url, use)
    let outcome = await LoadProgress.tell(
      { hears($0) }, of: { await outcome(url, use, sources, route, tapped: tapped) })
    if !Task.isCancelled { ended(url, use, outcome) }
    hears(nil)
    return outcome
  }

  private func outcome(
    _ url: String, _ use: ImageUse, _ sources: [PictureLoading.Source], _ route: PictureRoute?, tapped: Bool
  ) async -> Outcome {
    let key = Key.picture(url, use)
    if image(key) != nil { return .ready }
    guard let parsed = URL(string: url), let loadable = PublicHTTPSLoader.loadableURL(parsed) else { return .refused }
    let side = side(of: use)
    if let data = await disk?.data(for: url), let image = Self.decode(data, use, side: side) {
      keep(image, key)
      return .ready
    }
    if let copy = await disk?.copy(for: url), copy.isEnough(for: use, side: side),
      let image = copy.decode(use, side: side)
    {
      keep(image, key)
      return .ready
    }
    var outcome = Outcome.notCached
    for source in sources where !Task.isCancelled {
      outcome =
        switch source {
        case .site where !(route?.stillAsksSite(tapped: tapped) ?? true): .failed
        // The server takes larger originals than this phone, so it may hand over later what is too large here. What the
        // user tapped asks again by another tap: it may be mobile data.
        case .site:
          await downloadOriginal(url, loadable, use, tooLarge: sources.count > 1 && !tapped ? .failed : .refused)
        // Nothing else can bring what the user tapped.
        case .server(let strength):
          await downloadCopy(url, use, by: route, strength, insists: tapped && sources.count == 1)
        }
      if outcome != .failed { return outcome }
    }
    return outcome
  }

  private func side(of use: ImageUse) -> Int { pixelSizes[use] ?? 256 }

  private func downloadOriginal(
    _ url: String, _ loadable: URL, _ use: ImageUse, tooLarge: Outcome
  ) async -> Outcome {
    switch await fetch(loadable, Self.maximumDownload(use)) {
    case .failed: return .failed
    case .tooLarge: return tooLarge
    case .bytes(let data):
      guard let image = Self.decode(data, use, side: side(of: use)) else { return .refused }
      await disk?.store(data, for: url)
      keep(image, .picture(url, use))
      return .ready
    }
  }

  private func downloadCopy(
    _ url: String, _ use: ImageUse, by route: PictureRoute?, _ strength: MediaServerStrength, insists: Bool
  ) async -> Outcome {
    let side = side(of: use)
    guard let route,
      let picture = MediaServerPicture(
        address: url, fit: use == .avatar ? .cover : .inside, side: side, strength: strength)
    else { return .failed }
    switch await route.copy(of: picture, maximumSize: Self.maximumCopy(use), insists: insists) {
    case .failed: return .failed
    case .refused: return .refused
    case .copy(let sent):
      let copy = SmallCopy(sent, use, side: side)
      guard let image = copy.decode(use, side: side) else { return .failed }
      await disk?.store(copy, for: url)
      keep(image, .picture(url, use))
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

  /// Whether the picture at `url` is on the disk, in whatever size.
  func isOnDevice(_ url: String) async -> Bool { await disk?.holds(url) ?? false }

  /// The picture at `url` for the full screen, from the original on the disk, its longer side at most
  /// `FullPictureDecoder.side` pixels. Nil when the disk has no original: nothing is downloaded. Whoever shows it holds
  /// it: one can be larger than every thumbnail in memory together.
  public func full(_ url: String) async -> DecodedImage? {
    guard let data = await disk?.data(for: url) else { return nil }
    return await fullDecoder.decode(data)
  }

  /// The bytes of the picture at `url` as its own site has them, from the disk or else from there: a preview server
  /// hands over small copies only. For a tap that asks for this picture. Nobody looked yet whether they are one.
  public func originalBytes(_ url: String) async -> Download {
    if let data = await disk?.data(for: url) { return .bytes(data) }
    guard let parsed = URL(string: url), let loadable = PublicHTTPSLoader.loadableURL(parsed), !Task.isCancelled
    else { return .failed }
    return await fetch(loadable, Self.maximumOriginal)
  }

  /// As `full(_:)`, and without the original on the disk it is downloaded (`originalBytes(_:)`).
  public func original(_ url: String) async -> Original {
    switch await originalBytes(url) {
    case .failed: return .failed
    case .tooLarge: return .tooLarge
    case .bytes(let data):
      guard let image = await fullDecoder.decode(data) else { return .failed }
      await disk?.store(data, for: url)
      return .ready(image)
    }
  }

  /// Puts a decoded thumbnail in memory as the picture of `url` for `use` (pictures made on the device: tests, the
  /// synthetic timelines).
  public func keep(_ image: DecodedImage, for url: String, _ use: ImageUse) {
    keep(image, .picture(url, use))
  }

  /// Keeps on the disk the bytes this device put at `url` itself, or has from there, so they are not downloaded to be
  /// shown.
  public func store(_ data: Data, for url: String) async { await disk?.store(data, for: url) }

  func keep(_ image: DecodedImage, _ key: Key) {
    let cost = max(1, image.pixelWidth * image.pixelHeight * 4)
    memory.withLock { $0.insert(Held(image: image, markedAt: Date()), for: key, cost: cost) }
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
    var value: Value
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

  /// Another value of the same cost for a key that is there.
  mutating func replace(_ value: Value, for key: Key) { entries[key]?.value = value }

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
