import AccountKeys
import AstrenzaCore
import Foundation
import NostrKit
import RelayPool
import Resolvers
import Store
import StoreCore
import Sync
import TimelineSources

/// The production accounts: one GRDB store per account in Application Support (kept out of backups), the current
/// account and every account once confirmed in the user defaults, the sync over URLSession, and the system lifecycle
/// and network path. Only a confirmed account keeps its store: a lookup that was not confirmed deletes its own, and the
/// stores a lookup left behind (the app quit during it) are deleted at the next launch.
@MainActor
final class LiveAccountBackend: AccountBackend {
  static let currentAccountKey = "currentAccount"
  static let confirmedAccountsKey = "confirmedAccounts"

  private let defaults: UserDefaults
  private let directory: URL
  private let resolver = URLSessionNIP05Resolver(userAgent: RelayPoolConfiguration(seed: 0).userAgent)
  private var stores: [PublicKey: GRDBStore] = [:]
  let lifecycle: any ApplicationLifecycleSource = SystemApplicationLifecycleSource()
  let keys: any AccountKeyStore = KeychainKeyStore()

  init(defaults: UserDefaults = .standard, directory: URL = LiveAccountBackend.defaultDirectory) {
    self.defaults = defaults
    self.directory = directory
    removeUnconfirmedStores()
  }

  nonisolated static var defaultDirectory: URL {
    URL.applicationSupportDirectory.appending(path: "Accounts", directoryHint: .isDirectory)
  }

  /// The resolvers of a home timeline on `sync`: kind 0 and by-id note lookups through it, NIP-05 badges through this
  /// backend's lookups, and the app's picture cache, link page loader and resolver memory, which every home timeline
  /// shares.
  func makeResolvers(for sync: any AccountSync) -> Resolvers? {
    ResolverDisplay.shared.images = .app
    return Resolvers(environment: Self.resolverEnvironment(for: sync, nip05: resolver))
  }

  /// What the resolvers of a home timeline on `sync` run their jobs with; a card's tap reaches the sync's lookup as
  /// `tapped` (R7: the full plan in mobile data mode).
  static func resolverEnvironment(
    for sync: any AccountSync, nip05: any NIP05Resolving
  ) -> Resolvers.Environment {
    Resolvers.Environment(
      lookUpProfiles: { [sync] authors in await sync.lookUpProfiles(authors) },
      lookUpNotes: { [sync] ids, hints, tapped in await sync.lookUpNotes(ids, hints: hints, tapped: tapped) },
      nip05: nip05, images: .app, previews: previews, memory: .app,
      now: { Instant(milliseconds: Int64(ProcessInfo.processInfo.systemUptime * 1000)) })
  }

  /// The app's link page loader: its own session with the short timeout (`LinkPreviewLoader`).
  static let previews = LinkPreviewLoader.standard(userAgent: RelayPoolConfiguration(seed: 0).userAgent)

  var currentAccount: PublicKey? {
    get { defaults.string(forKey: Self.currentAccountKey).flatMap(PublicKey.init(hex:)) }
    set {
      defaults.set(newValue?.hex, forKey: Self.currentAccountKey)
      if let newValue {
        let known = accounts
        if !known.contains(newValue) { store(known + [newValue]) }
      }
    }
  }

  var accounts: [PublicKey] {
    var accounts = (defaults.stringArray(forKey: Self.confirmedAccountsKey) ?? []).compactMap(PublicKey.init(hex:))
    if let current = currentAccount, !accounts.contains(current) { accounts.append(current) }
    return accounts
  }

  private func store(_ accounts: [PublicKey]) {
    defaults.set(accounts.map(\.hex), forKey: Self.confirmedAccountsKey)
  }

  func entry(for account: PublicKey) async -> AccountListEntry {
    AccountListEntry(account: account, canWrite: (try? keys.hasKey(for: account)) ?? false)
  }

  func removeAccount(_ account: PublicKey) throws(AccountKeyError) {
    try keys.remove(for: account)
    store(accounts.filter { $0 != account })
  }

  /// The hex keys of the accounts ever confirmed (the current one among them): their stores stay on the device.
  var confirmedAccounts: Set<String> {
    var accounts = Set(defaults.stringArray(forKey: Self.confirmedAccountsKey) ?? [])
    if let current = defaults.string(forKey: Self.currentAccountKey) { accounts.insert(current) }
    return accounts
  }

  /// Deletes the store of an account that was looked up but not confirmed. Its sync must have stopped.
  func discardUnconfirmed(_ account: PublicKey) {
    guard !confirmedAccounts.contains(account.hex) else { return }
    stores[account] = nil
    removeStoreFiles(named: "\(account.hex).sqlite")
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

  func timelineStore(for account: PublicKey) throws -> any EventStore & Sendable {
    try store(for: account)
  }

  /// The account's store: its `timeline_anchor` and `read_marker` rows.
  func positionStore(for account: PublicKey) throws -> any HomePositionStore {
    StoredHomePosition(store: try store(for: account), account: account)
  }

  func drafts(for account: PublicKey) throws -> any ComposerDrafts { try store(for: account) }

  func mutes(for account: PublicKey) throws -> any DeviceMutes { try store(for: account) }

  func networkPaths() -> AsyncStream<NetworkPathStatus> {
    SystemNetworkPathSource().statuses()
  }

  /// The account's store, opened once per launch.
  func store(for account: PublicKey) throws -> GRDBStore {
    if let store = stores[account] { return store }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var excluded = URLResourceValues()
    excluded.isExcludedFromBackup = true
    var directory = directory
    try directory.setResourceValues(excluded)
    let file = directory.appending(path: "\(account.hex).sqlite", directoryHint: .notDirectory)
    let store = try GRDBStore(path: file.path(percentEncoded: false))
    stores[account] = store
    return store
  }

  /// The stores, with their journals, of the accounts not confirmed. Only files named for a key are touched.
  private func removeUnconfirmedStores() {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
    let confirmed = confirmedAccounts
    for name in names {
      let hex = String(name.prefix(64))
      guard name.dropFirst(64).hasPrefix(".sqlite"), PublicKey(hex: hex)?.hex == hex, !confirmed.contains(hex) else {
        continue
      }
      try? FileManager.default.removeItem(at: directory.appending(path: name, directoryHint: .notDirectory))
    }
  }

  private func removeStoreFiles(named name: String) {
    for suffix in ["", "-journal", "-wal", "-shm"] {
      try? FileManager.default.removeItem(at: directory.appending(path: name + suffix, directoryHint: .notDirectory))
    }
  }
}
