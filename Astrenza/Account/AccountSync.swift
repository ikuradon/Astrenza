import NostrKit
import RelayPool
import Store
import Sync

/// What the account screens need from the sync shell. `Sync` is the production one; the unit tests and the UI test
/// fixture use their own.
protocol AccountSync: AnyObject, Sendable {
  func discover() async
  func startHome() async
  func resume() async
  func stop() async
  func setNetworkPath(_ status: NetworkPathStatus) async
  func setMobileData(_ on: Bool) async
  func states() async -> AsyncStream<SyncState>
  /// Follows the app's lifecycle until the returned task is cancelled (subscribe first, then the snapshot).
  func follow(lifecycle source: some ApplicationLifecycleSource) async -> Task<Void, Never>
}

extension Sync: AccountSync {}

/// Where the accounts live: the current account, one store per account (its settings with it), the NIP-05 lookups,
/// the syncs, and the lifecycle and network path sources they follow.
@MainActor
protocol AccountBackend: AnyObject {
  /// The account the app opens with; nil until one was confirmed on the entry screen.
  var currentAccount: PublicKey? { get set }
  /// The key an entry names (an npub, an nprofile or a NIP-05 address).
  func resolve(_ entry: String) async throws(AccountEntry.Failure) -> PublicKey
  /// The account's saved sync settings, or the defaults.
  func settings(for account: PublicKey) -> SyncSettings
  func save(_ settings: SyncSettings, for account: PublicKey) throws
  func makeSync(account: PublicKey, settings: SyncSettings) throws -> any AccountSync
  /// Deletes what a lookup of an account that was never confirmed left on the device (its sync has stopped). An
  /// account confirmed before keeps its store.
  func discardUnconfirmed(_ account: PublicKey)
  var lifecycle: any ApplicationLifecycleSource { get }
  func networkPaths() -> AsyncStream<NetworkPathStatus>
}
