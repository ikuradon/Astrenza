// iOS only, though the package also builds on macOS: there its tests run on a developer's Mac, and code that is not
// compiled cannot reach that Mac's own keychain. The app's unit tests run this in the simulator (`AccountKeyStoreTests`).
#if os(iOS)
  import Foundation
  import NostrCrypto
  import NostrKit
  import Security

  /// The accounts' keys in the device's Keychain: one generic password item per account, readable only while the device
  /// is unlocked, never synchronised, and in no backup another device can read (decision 0006).
  public struct KeychainKeyStore: AccountKeyStore {
    public static let defaultService = "io.github.ikuradon.astrenza.account-key"
    private let service: String

    /// `service` names the items: tests use one of their own.
    public init(service: String = Self.defaultService) {
      self.service = service
    }

    public func save(_ key: SecretKey, for account: PublicKey) throws(AccountKeyError) {
      guard key.publicKey == account else { throw .wrongAccount }
      let value: [CFString: Any] = [
        kSecValueData: Data(key.bytes),
        kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
      ]
      // Changed in place, not removed and added again: a failure in between would lose the key.
      var status = SecItemUpdate(item(of: account) as CFDictionary, value as CFDictionary)
      if status == errSecItemNotFound {
        status = SecItemAdd(item(of: account).merging(value) { $1 } as CFDictionary, nil)
      }
      guard status == errSecSuccess else { throw .keychain(status) }
    }

    public func hasKey(for account: PublicKey) throws(AccountKeyError) -> Bool {
      switch SecItemCopyMatching(item(of: account) as CFDictionary, nil) {
      case errSecSuccess: true
      case errSecItemNotFound: false
      case let status: throw .keychain(status)
      }
    }

    public func signer(for account: PublicKey) throws(AccountKeyError) -> (any AccountSigner)? {
      try hasKey(for: account) ? KeychainSigner(publicKey: account, store: self) : nil
    }

    public func remove(for account: PublicKey) throws(AccountKeyError) {
      let status = SecItemDelete(item(of: account) as CFDictionary)
      guard status == errSecSuccess || status == errSecItemNotFound else { throw .keychain(status) }
    }

    /// The account's key; only `KeychainSigner` asks for it, and drops it once it is used.
    fileprivate func key(of account: PublicKey) throws(AccountKeyError) -> SecretKey {
      var result: CFTypeRef?
      let query = item(of: account).merging([kSecReturnData: true]) { $1 }
      let status = SecItemCopyMatching(query as CFDictionary, &result)
      if status == errSecItemNotFound { throw .noKey }
      guard status == errSecSuccess else { throw .keychain(status) }
      guard let data = result as? Data, let key = SecretKey(bytes: Array(data)), key.publicKey == account else {
        throw .keychain(errSecDecode)
      }
      return key
    }

    /// What names the account's one item. Not synchronizable is part of the name, so an item the iCloud Keychain brought
    /// would never be read or changed.
    private func item(of account: PublicKey) -> [CFString: Any] {
      [
        kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account.hex,
        kSecAttrSynchronizable: false,
      ]
    }
  }

  /// Signs, encrypts and decrypts with the key the Keychain holds for the account, read each time and dropped after it.
  public struct KeychainSigner: AccountSigner {
    public let publicKey: PublicKey
    fileprivate let store: KeychainKeyStore

    public func sign(_ draft: EventDraft) async throws -> Event {
      try store.key(of: publicKey).sign(draft)
    }

    public func decryptOwn(_ payload: String) async throws -> String {
      try store.key(of: publicKey).decrypt(payload, from: publicKey)
    }

    public func encrypt(_ text: String, to person: PublicKey) async throws -> String {
      try store.key(of: publicKey).encryptNIP44(text, to: person)
    }

    public func decrypt(_ payload: String, from person: PublicKey) async throws -> String {
      try store.key(of: publicKey).decrypt(payload, from: person)
    }
  }
#endif
