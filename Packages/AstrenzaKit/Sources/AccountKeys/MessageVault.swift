import CryptoKit
import Foundation
import NostrKit
import Synchronization

/// Seals what was decrypted for one account before it is kept on this device: direct messages, who wrote them and what
/// was not sent yet, and the private part of the mute list when a remote signer read it (decision 0006). Its key is not the account's: a remote signer never gives that one away, and what
/// is kept here is to be readable without asking it again.
public struct MessageVault: Sendable {
  private let key: SymmetricKey

  init(key: SymmetricKey) { self.key = key }

  /// `name`: what the sealed bytes are kept as. They open under no other, so nobody can exchange them in the file.
  public func seal(_ bytes: Data, as name: String) throws -> Data {
    try ChaChaPoly.seal(bytes, using: key, authenticating: Data(name.utf8)).combined
  }

  /// Nil for anything this key did not seal under this name.
  public func open(_ sealed: Data, as name: String) -> Data? {
    guard let box = try? ChaChaPoly.SealedBox(combined: sealed) else { return nil }
    return try? ChaChaPoly.open(box, using: key, authenticating: Data(name.utf8))
  }
}

/// Where the vaults' keys are kept, one per account.
public protocol VaultStore: Sendable {
  /// The account's vault, with a new key when it has none. An error is no "none": a new key then would lose everything
  /// the one before sealed.
  func vault(for account: PublicKey) throws(AccountKeyError) -> MessageVault
  /// Forgets the key: what it sealed can never be read again.
  func remove(for account: PublicKey) throws(AccountKeyError)
}

/// Vaults that end with the app, for tests and previews.
public final class InMemoryVaultStore: VaultStore {
  private let keys = Mutex<[PublicKey: SymmetricKey]>([:])

  public init() {}

  public func vault(for account: PublicKey) -> MessageVault {
    keys.withLock { keys in
      let key = keys[account] ?? SymmetricKey(size: .bits256)
      keys[account] = key
      return MessageVault(key: key)
    }
  }

  public func remove(for account: PublicKey) { keys.withLock { $0[account] = nil } }
}

// iOS only, for the reason `KeychainKeyStore` gives.
#if os(iOS)
  import Security

  /// The vaults' keys in the device's Keychain, beside the accounts' own and as they are: readable only while the device
  /// is unlocked, never synchronised, in no backup another device can read.
  public struct KeychainVaultStore: VaultStore {
    public static let defaultService = "io.github.ikuradon.astrenza.message-vault"
    private let service: String

    /// `service` names the items: tests use one of their own.
    public init(service: String = Self.defaultService) { self.service = service }

    public func vault(for account: PublicKey) throws(AccountKeyError) -> MessageVault {
      if let key = try key(of: account) { return MessageVault(key: key) }
      let new = SymmetricKey(size: .bits256)
      let value: [CFString: Any] = [
        kSecValueData: new.withUnsafeBytes { Data($0) },
        kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
      ]
      let status = SecItemAdd(item(of: account).merging(value) { $1 } as CFDictionary, nil)
      if status == errSecSuccess { return MessageVault(key: new) }
      // Another call made one in between: that one counts.
      guard status == errSecDuplicateItem, let key = try key(of: account) else { throw .keychain(status) }
      return MessageVault(key: key)
    }

    public func remove(for account: PublicKey) throws(AccountKeyError) {
      let status = SecItemDelete(item(of: account) as CFDictionary)
      guard status == errSecSuccess || status == errSecItemNotFound else { throw .keychain(status) }
    }

    private func key(of account: PublicKey) throws(AccountKeyError) -> SymmetricKey? {
      var result: CFTypeRef?
      let query = item(of: account).merging([kSecReturnData: true]) { $1 }
      let status = SecItemCopyMatching(query as CFDictionary, &result)
      if status == errSecItemNotFound { return nil }
      guard status == errSecSuccess else { throw .keychain(status) }
      guard let data = result as? Data, data.count == 32 else { throw .keychain(errSecDecode) }
      return SymmetricKey(data: data)
    }

    private func item(of account: PublicKey) -> [CFString: Any] {
      [
        kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account.hex,
        kSecAttrSynchronizable: false,
      ]
    }
  }
#endif
