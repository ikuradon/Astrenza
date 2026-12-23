// iOS only, like the stores on top of it (`KeychainKeyStore`).
#if os(iOS)
  import Foundation
  import NostrKit
  import Security

  /// One generic password item per account in the device's Keychain, under one service name: readable only while the
  /// device is unlocked, never synchronised, and in no backup another device can read (decision 0006).
  struct KeychainItems: Sendable {
    let service: String

    func save(_ data: Data, for account: PublicKey) throws(AccountKeyError) {
      let value: [CFString: Any] = [
        kSecValueData: data,
        kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
      ]
      // Changed in place, not removed and added again: a failure in between would lose the key.
      var status = SecItemUpdate(item(of: account) as CFDictionary, value as CFDictionary)
      if status == errSecItemNotFound {
        status = SecItemAdd(item(of: account).merging(value) { $1 } as CFDictionary, nil)
      }
      guard status == errSecSuccess else { throw .keychain(status) }
    }

    func has(_ account: PublicKey) throws(AccountKeyError) -> Bool {
      switch SecItemCopyMatching(item(of: account) as CFDictionary, nil) {
      case errSecSuccess: true
      case errSecItemNotFound: false
      case let status: throw .keychain(status)
      }
    }

    /// Nil when there is none.
    func data(of account: PublicKey) throws(AccountKeyError) -> Data? {
      var result: CFTypeRef?
      let query = item(of: account).merging([kSecReturnData: true]) { $1 }
      let status = SecItemCopyMatching(query as CFDictionary, &result)
      if status == errSecItemNotFound { return nil }
      guard status == errSecSuccess else { throw .keychain(status) }
      guard let data = result as? Data else { throw .keychain(errSecDecode) }
      return data
    }

    func remove(_ account: PublicKey) throws(AccountKeyError) {
      let status = SecItemDelete(item(of: account) as CFDictionary)
      guard status == errSecSuccess || status == errSecItemNotFound else { throw .keychain(status) }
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
#endif
