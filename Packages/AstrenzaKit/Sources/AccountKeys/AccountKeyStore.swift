import NostrCrypto
import NostrKit
import Synchronization

/// Where the accounts' private keys are kept, one per account (decision 0006). Nothing reads a key back out of it: it
/// gives signers.
public protocol AccountKeyStore: Sendable {
  /// Keeps `key` for `account`, in place of the one kept before. A key of another account is refused: what it signs
  /// would not be the account's.
  func save(_ key: SecretKey, for account: PublicKey) throws(AccountKeyError)
  /// Whether a key is kept for the account, without reading it. An error is no "no": the store could not be asked.
  func hasKey(for account: PublicKey) throws(AccountKeyError) -> Bool
  /// What signs for the account, reads what it encrypted to itself, and writes and reads its messages; nil when no key is kept for it. It reads the key
  /// again every time, so one removed meanwhile signs and decrypts nothing more.
  func signer(for account: PublicKey) throws(AccountKeyError) -> (any AccountSigner)?
  /// Whether a key is kept that can be used right now: not while the device is locked. The key is read and dropped.
  func canSign(for account: PublicKey) -> Bool
  /// Forgets the account's key; nothing happens when none is kept.
  func remove(for account: PublicKey) throws(AccountKeyError)
}

extension AccountKeyStore {
  /// For a store that says nothing of its keys while they cannot be used.
  public func canSign(for account: PublicKey) -> Bool { (try? hasKey(for: account)) == true }
}

public enum AccountKeyError: Error, Hashable, Sendable {
  /// The key belongs to another account. Nothing was saved.
  case wrongAccount
  /// No key is kept for the account any more.
  case noKey
  /// The Keychain refused, with its `OSStatus` (`errSecInteractionNotAllowed` on a locked device).
  case keychain(Int32)
}

/// Keys in memory only, for tests and previews.
public final class InMemoryAccountKeyStore: AccountKeyStore {
  private let keys = Mutex<[PublicKey: SecretKey]>([:])

  public init() {}

  public func save(_ key: SecretKey, for account: PublicKey) throws(AccountKeyError) {
    guard key.publicKey == account else { throw .wrongAccount }
    keys.withLock { $0[account] = key }
  }

  public func hasKey(for account: PublicKey) -> Bool { key(for: account) != nil }

  public func signer(for account: PublicKey) -> (any AccountSigner)? {
    hasKey(for: account) ? Signer(publicKey: account, store: self) : nil
  }

  public func remove(for account: PublicKey) {
    keys.withLock { $0[account] = nil }
  }

  private func key(for account: PublicKey) -> SecretKey? { keys.withLock { $0[account] } }

  private struct Signer: AccountSigner {
    let publicKey: PublicKey
    let store: InMemoryAccountKeyStore

    func sign(_ draft: EventDraft) async throws -> Event { try key().sign(draft) }

    func decryptOwn(_ payload: String) async throws -> String { try key().decrypt(payload, from: publicKey) }

    func encrypt(_ text: String, to person: PublicKey) async throws -> String {
      try key().encryptNIP44(text, to: person)
    }

    func decrypt(_ payload: String, from person: PublicKey) async throws -> String {
      try key().decrypt(payload, from: person)
    }

    private func key() throws(AccountKeyError) -> SecretKey {
      guard let key = store.key(for: publicKey) else { throw .noKey }
      return key
    }
  }
}
