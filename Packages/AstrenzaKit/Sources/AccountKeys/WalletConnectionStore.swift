import Foundation
import NostrKit
import Synchronization
import WalletCore

/// Where the accounts' connections to their wallets are kept, at most one per account (decision 0006): each holds a key
/// that can spend money. It is under the same rules as an account's own key, and apart from it.
public protocol WalletConnectionStore: Sendable {
  /// Keeps `connection` for `account`, in place of the one kept before.
  func save(_ connection: WalletConnection, for account: PublicKey) throws(AccountKeyError)
  /// Nil when none is kept. An error is no "no": the store could not be asked.
  func connection(for account: PublicKey) throws(AccountKeyError) -> WalletConnection?
  /// Forgets the account's connection with its key; nothing happens when none is kept.
  func remove(for account: PublicKey) throws(AccountKeyError)
}

/// Connections in memory only, for tests and previews.
public final class InMemoryWalletConnectionStore: WalletConnectionStore {
  private let connections = Mutex<[PublicKey: Data]>([:])

  public init() {}

  public func save(_ connection: WalletConnection, for account: PublicKey) {
    connections.withLock { $0[account] = connection.stored }
  }

  public func connection(for account: PublicKey) -> WalletConnection? {
    connections.withLock { $0[account] }.flatMap(WalletConnection.init(stored:))
  }

  public func remove(for account: PublicKey) {
    connections.withLock { $0[account] = nil }
  }
}

#if os(iOS)
  import Security

  /// The connections in the device's Keychain (`KeychainItems`), beside the accounts' keys and apart from them.
  public struct KeychainWalletConnectionStore: WalletConnectionStore {
    public static let defaultService = "io.github.ikuradon.astrenza.wallet-connection"
    private let items: KeychainItems

    /// `service` names the items: tests use one of their own.
    public init(service: String = Self.defaultService) {
      items = KeychainItems(service: service)
    }

    public func save(_ connection: WalletConnection, for account: PublicKey) throws(AccountKeyError) {
      try items.save(connection.stored, for: account)
    }

    public func connection(for account: PublicKey) throws(AccountKeyError) -> WalletConnection? {
      guard let data = try items.data(of: account) else { return nil }
      guard let connection = WalletConnection(stored: data) else { throw .keychain(errSecDecode) }
      return connection
    }

    public func remove(for account: PublicKey) throws(AccountKeyError) { try items.remove(account) }
  }
#endif
