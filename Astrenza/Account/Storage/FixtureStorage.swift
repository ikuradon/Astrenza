import TimelineSources

#if DEBUG
  import Foundation
  import NostrCrypto
  import NostrKit
  import Resolvers
  import Store
  import StoreCore

  /// What the fixture accounts keep, for the storage page and nothing else: the other screens read their own store. A
  /// store in memory for each account, made when the page asks for it, and a folder of files that are no pictures.
  @MainActor
  final class FixtureStorage {
    /// The oldest posts of a store: older than every limit, and than everything on Home (`FixtureTimeline.start`).
    static let oldPosts = 640
    private static let oldest: Int64 = 1_600_000_000

    var limits = StorageLimits()
    private(set) lazy var pictures = Self.makePictures()
    private var stores: [PublicKey: GRDBStore] = [:]

    func store(of account: PublicKey) throws -> GRDBStore {
      if let store = stores[account] { return store }
      let store = try GRDBStore()
      _ = try store.insert(Self.events(of: account).compactMap { VerifiedEvent(verifying: $0) }, from: nil)
      stores[account] = store
      return store
    }

    private static func events(of account: PublicKey) throws -> [NostrKit.Event] {
      let author = SecretKey.oneTime()
      let now = Int64(Date.now.timeIntervalSince1970)
      func post(_ number: Int, at time: Int64) throws -> NostrKit.Event {
        let words = (0..<400).map { "word\((number * 31 + $0 * 7) % 997)" }.joined(separator: " ")
        return try author.sign(EventDraft(kind: 1, content: "Synthetic post \(number): \(words)", createdAt: time))
      }
      let old = try (0..<oldPosts).map { try post($0, at: oldest + Int64($0) * 9_000) }
      let new = try (0..<200).map { try post(oldPosts + $0, at: now - Int64($0) * 600) }
      let profile = String(repeating: "A synthetic profile. ", count: 40)
      let people = try (0..<120).map { number in
        try SecretKey.oneTime().sign(
          EventDraft(kind: 0, content: #"{"name":"person\#(number)","about":"\#(profile)"}"#, createdAt: oldest))
      }
      let sealed = String(repeating: "synthetic", count: 160)
      let messages = try (0..<60).map { number in
        try SecretKey.oneTime().sign(
          EventDraft(kind: 1059, content: sealed, tags: [["p", account.hex]], createdAt: oldest + Int64(number)))
      }
      return old + new + people + messages
    }

    private static func makePictures() -> ImageCache {
      let folder = URL.temporaryDirectory.appending(path: "FixtureStorage", directoryHint: .isDirectory)
      try? FileManager.default.removeItem(at: folder)
      try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      for number in 0..<6 {
        try? Data(count: 300_000 + number * 100_000).write(to: folder.appending(path: "picture-\(number)"))
      }
      return ImageCache(pixelSizes: [:], directory: folder) { (_, _) -> Data? in nil }
    }
  }

  extension FixtureAccountBackend {
    var storageLimits: StorageLimits {
      get { storageFixture.limits }
      set { storageFixture.limits = newValue }
    }
    var pictureCache: ImageCache { storageFixture.pictures }
    func storage(of account: PublicKey) throws -> AccountStorage {
      AccountStorage(store: try storageFixture.store(of: account))
    }
  }

  extension FixtureSync {
    func cleanUp(_ policy: @escaping @Sendable () async -> RetentionPolicy?) async -> RetentionReport? {
      guard let policy = await policy(), let store = try? await storage?.store(of: account) else { return nil }
      return try? store.evict(policy)
    }
  }
#endif
