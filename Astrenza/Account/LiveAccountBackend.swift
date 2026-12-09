import Foundation
import NostrKit
import RelayPool
import Store
import Sync

/// The production accounts: one GRDB store per account in Application Support, the current account in the user
/// defaults, the sync over URLSession, and the system lifecycle and network path.
@MainActor
final class LiveAccountBackend: AccountBackend {
  static let currentAccountKey = "currentAccount"

  private let defaults: UserDefaults
  private let directory: URL
  private let resolver = URLSessionNIP05Resolver(userAgent: RelayPoolConfiguration(seed: 0).userAgent)
  private var stores: [PublicKey: GRDBStore] = [:]
  let lifecycle: any ApplicationLifecycleSource = SystemApplicationLifecycleSource()

  init(defaults: UserDefaults = .standard, directory: URL = LiveAccountBackend.defaultDirectory) {
    self.defaults = defaults
    self.directory = directory
  }

  nonisolated static var defaultDirectory: URL {
    URL.applicationSupportDirectory.appending(path: "Accounts", directoryHint: .isDirectory)
  }

  var currentAccount: PublicKey? {
    get { defaults.string(forKey: Self.currentAccountKey).flatMap(PublicKey.init(hex:)) }
    set { defaults.set(newValue?.hex, forKey: Self.currentAccountKey) }
  }

  func resolve(_ entry: String) async throws(AccountEntry.Failure) -> PublicKey {
    try await AccountEntry.resolve(entry, nip05: resolver).0
  }

  func settings(for account: PublicKey) -> SyncSettings {
    (try? store(for: account).syncSettings(account: account)) ?? SyncSettings()
  }

  func save(_ settings: SyncSettings, for account: PublicKey) throws {
    try store(for: account).save(settings, account: account)
  }

  func makeSync(account: PublicKey, settings: SyncSettings) throws -> any AccountSync {
    Sync(account: account, settings: settings, environment: .live(store: try store(for: account)))
  }

  func networkPaths() -> AsyncStream<NetworkPathStatus> {
    SystemNetworkPathSource().statuses()
  }

  /// The account's store, opened once per launch.
  func store(for account: PublicKey) throws -> GRDBStore {
    if let store = stores[account] { return store }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appending(path: "\(account.hex).sqlite", directoryHint: .notDirectory)
    let store = try GRDBStore(path: file.path(percentEncoded: false))
    stores[account] = store
    return store
  }
}
