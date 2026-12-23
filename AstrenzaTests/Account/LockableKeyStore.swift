import AccountKeys
import NostrCrypto
import NostrKit
import Synchronization

/// Keys in memory behind a lock: locked, it refuses everything, as the Keychain does on a locked device.
final class LockableKeyStore: AccountKeyStore {
  private let keys = InMemoryAccountKeyStore()
  private let locked: Mutex<Bool>

  init(locked: Bool) { self.locked = Mutex(locked) }

  func unlock() { locked.withLock { $0 = false } }

  func save(_ key: SecretKey, for account: PublicKey) throws(AccountKeyError) {
    try check()
    try keys.save(key, for: account)
  }

  /// Saves it although the store is locked: a key from before.
  func keep(_ key: SecretKey) throws { try keys.save(key, for: key.publicKey) }

  func hasKey(for account: PublicKey) throws(AccountKeyError) -> Bool {
    try check()
    return keys.hasKey(for: account)
  }

  func signer(for account: PublicKey) throws(AccountKeyError) -> (any EventSigner & SelfDecrypter)? {
    try check()
    return keys.signer(for: account)
  }

  func remove(for account: PublicKey) throws(AccountKeyError) {
    try check()
    keys.remove(for: account)
  }

  private func check() throws(AccountKeyError) {
    if locked.withLock({ $0 }) { throw .keychain(-25308) }
  }
}
