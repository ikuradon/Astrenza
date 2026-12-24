import Foundation
import MediaServerCore
import NostrKit
import Synchronization

/// Where the accounts' sign-ins with their preview servers are kept, at most one per account (docs/decisions/0010):
/// each holds the key this phone asks that one server with. An account's own key is never in here.
public protocol MediaServerSignInStore: Sendable {
  /// Keeps `signIn` for `account`, in place of the one kept before.
  func save(_ signIn: MediaServerSignIn, for account: PublicKey) throws(AccountKeyError)
  /// Nil when none is kept. An error is no "no": the store could not be asked.
  func signIn(for account: PublicKey) throws(AccountKeyError) -> MediaServerSignIn?
  /// Forgets the account's sign-in with its key; nothing happens when none is kept.
  func remove(for account: PublicKey) throws(AccountKeyError)
}

/// Sign-ins in memory only, for tests and previews.
public final class InMemoryMediaServerSignInStore: MediaServerSignInStore {
  private let signIns = Mutex<[PublicKey: Data]>([:])

  public init() {}

  public func save(_ signIn: MediaServerSignIn, for account: PublicKey) {
    signIns.withLock { $0[account] = signIn.stored }
  }

  public func signIn(for account: PublicKey) -> MediaServerSignIn? {
    signIns.withLock { $0[account] }.flatMap(MediaServerSignIn.init(stored:))
  }

  public func remove(for account: PublicKey) {
    signIns.withLock { $0[account] = nil }
  }
}

#if os(iOS)
  import Security

  /// The sign-ins in the device's Keychain (`KeychainItems`), beside the accounts' keys and apart from them.
  public struct KeychainMediaServerSignInStore: MediaServerSignInStore {
    public static let defaultService = "io.github.ikuradon.astrenza.media-server"
    private let items: KeychainItems

    /// `service` names the items: tests use one of their own.
    public init(service: String = Self.defaultService) {
      items = KeychainItems(service: service)
    }

    public func save(_ signIn: MediaServerSignIn, for account: PublicKey) throws(AccountKeyError) {
      try items.save(signIn.stored, for: account)
    }

    public func signIn(for account: PublicKey) throws(AccountKeyError) -> MediaServerSignIn? {
      guard let data = try items.data(of: account) else { return nil }
      guard let signIn = MediaServerSignIn(stored: data) else { throw .keychain(errSecDecode) }
      return signIn
    }

    public func remove(for account: PublicKey) throws(AccountKeyError) { try items.remove(account) }
  }
#endif
