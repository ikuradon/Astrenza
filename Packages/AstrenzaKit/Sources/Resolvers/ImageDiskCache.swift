import CryptoKit
import Foundation
import HTTPFetch
import MediaServerCore
import ResolverCore

/// A small copy of a picture from a preview server, as it is kept on the disk: with the original's size, since every
/// size the app keeps or lays out is the original's.
struct SmallCopy: Sendable {
  let bytes: Data
  /// The original's.
  let width: Int
  let height: Int
  /// How long the longer side was asked to be: it serves everything that asks for no more.
  let longerSide: Int
  /// Not in its file: whoever hears of it when the copy arrives keeps it with the picture's size.
  var blurhash: String?

  init(_ copy: MediaServerCopy, _ use: ImageUse, side: Int) {
    (bytes, width, height) = (copy.bytes, copy.width, copy.height)
    longerSide = Self.longerSide(use, side: side, width: width, height: height)
    blurhash = copy.blurhash?.text
  }

  private static func longerSide(_ use: ImageUse, side: Int, width: Int, height: Int) -> Int {
    use == .avatar
      ? ImageThumbnail.longerSide(filling: side, width: width, height: height) : min(side, max(width, height))
  }

  func isEnough(for use: ImageUse, side: Int) -> Bool {
    Self.longerSide(use, side: side, width: width, height: height) <= longerSide
  }

  func decode(_ use: ImageUse, side: Int) -> DecodedImage? {
    ImageCache.decode(bytes, use, side: side).map {
      DecodedImage(
        cgImage: $0.cgImage, sourceWidth: width, sourceHeight: height, isFromCopy: true, blurhash: blurhash)
    }
  }

  // MARK: - Its file

  private static let mark = Data("SMALLv1\n".utf8)
  private static let headLength = mark.count + 12

  var file: Data {
    var file = Self.mark
    for number in [width, height, longerSide] {
      withUnsafeBytes(of: UInt32(clamping: number).bigEndian) { file.append(contentsOf: $0) }
    }
    return file + bytes
  }

  init?(file: Data) {
    guard file.count > Self.headLength, file.starts(with: Self.mark) else { return nil }
    let numbers = (0..<3).map { index in
      file.dropFirst(Self.mark.count + 4 * index).prefix(4).reduce(0) { $0 << 8 | Int($1) }
    }
    guard numbers.allSatisfy({ $0 > 0 }) else { return nil }
    (width, height, longerSide) = (numbers[0], numbers[1], numbers[2])
    bytes = Data(file.dropFirst(Self.headLength))
  }
}

/// How much of the pictures stays on the disk.
public struct PictureLimits: Hashable, Sendable {
  /// In bytes.
  public var capacity: Int
  /// A picture not shown for this long goes; nil: it stays while there is room.
  public var maximumAge: Duration?

  public init(capacity: Int, maximumAge: Duration? = nil) {
    self.capacity = capacity
    self.maximumAge = maximumAge
  }
}

/// The downloaded bytes of pictures, trimmed by last use: for each URL a file of the original, or one of a small copy.
actor ImageDiskCache {
  let directory: URL
  private(set) var limits: PictureLimits
  /// The bytes in the directory, once counted.
  private var total: Int?

  init(directory: URL, limits: PictureLimits) {
    self.directory = directory
    self.limits = limits
  }

  /// Other limits, which count at once.
  func setLimits(_ limits: PictureLimits) {
    self.limits = limits
    trim(now: Date())
  }

  /// The bytes in the directory.
  func size() -> Int {
    let size = countBytes()
    total = size
    return size
  }

  /// Deletes every file.
  func clear() {
    for file in files() { try? FileManager.default.removeItem(at: file.url) }
    total = nil
  }

  static func fileName(_ url: String) -> String {
    SHA256.hash(data: Data(url.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  static func copyFileName(_ url: String) -> String { fileName(url) + ".small" }

  /// The original.
  func data(for url: String) -> Data? { read(Self.fileName(url)) }

  func copy(for url: String) -> SmallCopy? { read(Self.copyFileName(url)).flatMap(SmallCopy.init(file:)) }

  /// Whether either is there.
  func holds(_ url: String) -> Bool {
    [Self.fileName(url), Self.copyFileName(url)].contains {
      FileManager.default.fileExists(atPath: directory.appending(path: $0).path(percentEncoded: false))
    }
  }

  private func read(_ name: String) -> Data? {
    let file = directory.appending(path: name)
    guard let data = try? Data(contentsOf: file) else { return nil }
    mark(name, at: Date())
    return data
  }

  /// Shown from memory, without its file.
  func wasShown(_ url: String, at time: Date) {
    for name in [Self.fileName(url), Self.copyFileName(url)] { mark(name, at: time) }
  }

  private func mark(_ name: String, at time: Date) {
    try? FileManager.default.setAttributes(
      [.modificationDate: time], ofItemAtPath: directory.appending(path: name).path)
  }

  /// The original, which takes the place of a small copy.
  func store(_ data: Data, for url: String) {
    guard write(data, Self.fileName(url)) else { return }
    let copy = directory.appending(path: Self.copyFileName(url))
    let size = size(of: copy)
    if size > 0, (try? FileManager.default.removeItem(at: copy)) != nil { total = total.map { $0 - size } }
  }

  /// Not beside the original, which came meanwhile and serves everything.
  func store(_ copy: SmallCopy, for url: String) {
    guard size(of: directory.appending(path: Self.fileName(url))) == 0 else { return }
    _ = write(copy.file, Self.copyFileName(url))
  }

  private func size(of file: URL) -> Int { (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }

  private func write(_ data: Data, _ name: String) -> Bool {
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appending(path: name)
    let previous = size(of: file)
    guard (try? data.write(to: file, options: .atomic)) != nil else { return false }
    total = (total ?? countBytes()) - previous + data.count
    if let total, total > limits.capacity { trim() }
    return true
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

  /// Deletes what was not used for longer than the limit.
  func trim(now: Date) {
    if let age = limits.maximumAge {
      let oldest = now.addingTimeInterval(-Double(age.components.seconds))
      for file in files() where file.date < oldest { try? FileManager.default.removeItem(at: file.url) }
    }
    if size() > limits.capacity { trim() }
  }

  /// Deletes the least recently used files until the directory holds at most 80 % of the capacity.
  private func trim() {
    var remaining = countBytes()
    let target = limits.capacity / 5 * 4
    for file in files().sorted(by: { ($0.date, $0.url.lastPathComponent) < ($1.date, $1.url.lastPathComponent) }) {
      guard remaining > target else { break }
      if (try? FileManager.default.removeItem(at: file.url)) != nil { remaining -= file.size }
    }
    total = remaining
  }
}
