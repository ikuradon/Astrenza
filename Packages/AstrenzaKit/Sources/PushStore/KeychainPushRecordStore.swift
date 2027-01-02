// iOS only, as every store in the Keychain: package tests run on a developer's Mac and must not reach its keychain.
#if os(iOS)
  import Foundation
  import PushCore
  import Security

  /// One generic password item for each push server. Readable from the first unlock on, since a push comes to a locked
  /// phone; on this device only, in no backup another one could read, and never synchronised.
  public struct KeychainPushRecordStore: PushRecordStore {
    public static let defaultService = "cat.labo.astrenza.push-server"
    private let service: String
    private let group: String?

    /// `group`: the one the app shares with its notification extension and with nothing else; nil: the app's own, in a
    /// build without push. `service` names the items: tests use one of their own.
    public init(group: String?, service: String = Self.defaultService) { (self.group, self.service) = (group, service) }

    public func records() throws(PushStoreError) -> [PushRecord] {
      var result: CFTypeRef?
      let query = all.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitAll]) { $1 }
      let status = SecItemCopyMatching(query as CFDictionary, &result)
      if status == errSecItemNotFound { return [] }
      guard status == errSecSuccess, let items = result as? [Data] else { throw PushStoreError(status: status) }
      // One that cannot be read has no keys a push could be opened with: it is made anew with the next registration.
      return items.compactMap(PushRecord.init(stored:)).sorted { $0.server < $1.server }
    }

    public func save(_ record: PushRecord) throws(PushStoreError) {
      let value: [CFString: Any] = [
        kSecValueData: record.stored, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
      ]
      let item = item(of: record.server)
      // Changed in place, not removed and added again: a failure in between would lose the keys.
      var status = SecItemUpdate(item as CFDictionary, value as CFDictionary)
      if status == errSecItemNotFound { status = SecItemAdd(item.merging(value) { $1 } as CFDictionary, nil) }
      guard status == errSecSuccess else { throw PushStoreError(status: status) }
    }

    public func remove(_ server: PushOrigin) throws(PushStoreError) { try delete(item(of: server)) }

    public func removeAll() throws(PushStoreError) { try delete(all) }

    private func delete(_ items: [CFString: Any]) throws(PushStoreError) {
      let status = SecItemDelete(items as CFDictionary)
      guard status == errSecSuccess || status == errSecItemNotFound else { throw PushStoreError(status: status) }
    }

    private func item(of server: PushOrigin) -> [CFString: Any] { all.merging([kSecAttrAccount: server.name]) { $1 } }

    private var all: [CFString: Any] {
      var items: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrSynchronizable: false,
      ]
      if let group { items[kSecAttrAccessGroup] = group }
      return items
    }
  }
#endif
