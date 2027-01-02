import Foundation
import NostrKit
import PushCore
import PushStore
import Security
import Testing

/// The records' Keychain, in the simulator's, under a service name of the test's own.
struct PushRecordStoreTests {
  private let service = "cat.labo.astrenza.tests.\(UUID().uuidString)"

  /// A push comes to a locked phone, so they can be read from the first unlock on, on this device alone.
  @Test func aRecordIsKeptOnThisDeviceAndRemoved() throws {
    let store = KeychainPushRecordStore(group: nil, service: service)
    defer { try? store.removeAll() }
    let server = try #require(PushOrigin("push.example.com"))
    let other = try #require(PushOrigin("push.example.org"))
    #expect(try store.records().isEmpty)
    var record = PushRecord(server: server)
    try store.save(record)
    try store.save(PushRecord(server: other))
    record.name = "Example"
    try store.save(record)
    #expect(try store.records().map(\.server) == [server, other])
    #expect(try store.records().first?.name == "Example")

    let query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecMatchLimit: kSecMatchLimitAll,
      kSecAttrSynchronizable: kSecAttrSynchronizableAny, kSecReturnAttributes: true,
    ]
    var result: CFTypeRef?
    try #require(SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess)
    let items = try #require(result as? [[String: Any]])
    #expect(items.count == 2)
    for item in items {
      #expect(
        item[kSecAttrAccessible as String] as? String
          == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
      #expect(item[kSecAttrSynchronizable as String] as? Bool != true)
    }
    try store.remove(server)
    #expect(try store.records().map(\.server) == [other])
  }
}
