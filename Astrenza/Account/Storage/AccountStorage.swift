import Foundation
import NostrKit
import Pictures
import Resolvers
import Store

/// What one account keeps on this device, as the storage page counts and cleans it. The Keychain's items are a few
/// bytes and not counted.
struct AccountStorage: Sendable {
  /// What was read of it.
  struct Use: Sendable {
    let size: StoreSize
    /// The files beside the store.
    let files: Int64
    let old: RetentionEstimate
  }

  let store: GRDBStore
  /// Beside the store: the pictures of drafts, and what was learned of links and of when profiles were asked for
  /// (`KeptLinks`).
  var files: [URL] = []
  /// Of `files`, the drafts' pictures.
  var draftPictures: URL?

  /// How much there is, and how much of it `policy` would delete. Nil when the store cannot be read, or the task was
  /// cancelled.
  @concurrent
  func use(_ policy: RetentionPolicy?) async -> Use? {
    guard let size = try? store.size() else { return nil }
    var old = RetentionEstimate()
    if let policy {
      guard let counted = try? store.estimate(policy, size: size) else { return nil }
      old = counted
    }
    return Use(size: size, files: files.reduce(0) { $0 + Self.bytes(at: $1) }, old: old)
  }

  /// The second before which posts may go that are kept for `days`.
  @concurrent
  func before(days: Int, now: Date) async -> Int64 {
    let newest = try? store.events(matching: Filter(limit: 1)).first?.createdAt
    return StorageLimits.before(days: days, now: now, newest: newest)
  }

  /// The posts answered or quoted by drafts that have pictures and no text yet: the store knows only of texts.
  @concurrent
  func draftTargets() async -> Set<EventID> {
    guard let draftPictures else { return [] }
    return Set(DraftPictureFiles(directory: draftPictures).places().compactMap(\.post))
  }

  /// A step of a clean-up of an account nothing runs for.
  @concurrent
  func evict(_ policy: RetentionPolicy) async -> RetentionReport? { try? store.evict(policy) }

  /// What is past the end its writer gave it goes, whatever is kept (docs/spec.md, "Storage"), but for what open screens
  /// show. It is short, and no coverage is cut for it, so it needs no turn of the sync.
  @concurrent
  func dropEnded(but shown: Set<EventID>) async { _ = try? store.dropEnded(but: shown) }

  /// After the last step: the records of relays for events that are gone, and the empty pages, each in short steps.
  @concurrent
  func giveBack(sweeps: Bool) async {
    if sweeps { _ = try? store.compactSeenRecords() }
    while !Task.isCancelled, (try? store.giveBack()) == true {}
  }

  enum Compacted: Sendable {
    /// Done, or there was nothing to do.
    case done
    /// The device needs this many bytes free for it.
    case needsRoom(Int64)
    case failed
  }

  /// Less than this is not worth writing a whole file anew for.
  static let worthIt: Int64 = 1_000_000

  /// Writes a store anew that cannot give its empty pages back otherwise (`GRDBStore.compact`).
  @concurrent
  func compact() async -> Compacted {
    guard let size = try? store.size() else { return .failed }
    guard size.unused >= Self.worthIt else { return .done }
    if let room = Self.room, room < size.roomToCompact { return .needsRoom(size.roomToCompact) }
    return (try? store.compact()) == nil ? .failed : .done
  }

  /// The free bytes of the device; nil: it does not say.
  private static var room: Int64? {
    let values = try? URL.homeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
    return values?.volumeAvailableCapacityForImportantUsage
  }

  /// A file's bytes, or those of everything in a folder.
  private static func bytes(at url: URL) -> Int64 {
    let keys: Set<URLResourceKey> = [.fileSizeKey, .isRegularFileKey]
    func size(_ file: URL) -> Int64 {
      guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true else { return 0 }
      return Int64(values.fileSize ?? 0)
    }
    let inside = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys))
    return size(url) + (inside?.reduce(0) { $0 + (($1 as? URL).map(size) ?? 0) } ?? 0)
  }
}

extension AccountBackend {
  // Backends without files (test fakes) keep nothing that could be counted.
  var storageLimits: StorageLimits {
    get { StorageLimits() }
    set { _ = newValue }
  }
  var pictureCache: ImageCache { ImageCache(pixelSizes: [:], directory: nil) { (_, _) -> Data? in nil } }
  func storage(of account: PublicKey) throws -> AccountStorage { throw AccountNotListed() }
}
