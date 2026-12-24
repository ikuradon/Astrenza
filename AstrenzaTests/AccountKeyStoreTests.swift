import AccountKeys
import DebugTimelineWorld
import Foundation
import MediaServerCore
import NostrCrypto
import NostrKit
import RelayCore
import Security
import SignerCore
import Testing
import WalletCore

/// The keys' Keychain, in the simulator's: package tests run on a developer's Mac, where the code is not even compiled.
/// Throwaway keys only, under a service name of the test's own, removed at its end.
struct AccountKeyStoreTests {
  private let alice = TestSigner(label: "keychain-alice")
  private let bob = TestSigner(label: "keychain-bob")
  private let service = "io.github.ikuradon.astrenza.tests.\(UUID().uuidString)"
  private let draft = EventDraft(kind: 1, content: "hello", createdAt: 1_700_000_000)

  /// Every item under the test's service name, those the iCloud Keychain would carry included.
  private func items() throws -> [[String: Any]] {
    let query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecMatchLimit: kSecMatchLimitAll,
      kSecAttrSynchronizable: kSecAttrSynchronizableAny, kSecReturnAttributes: true,
    ]
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return [] }
    try #require(status == errSecSuccess, "the Keychain answered \(status)")
    return try #require(result as? [[String: Any]])
  }

  @Test func keepsSignsAndDecryptsWithReplacesAndRemovesAKey() async throws {
    let store = KeychainKeyStore(service: service)
    defer { try? store.remove(for: alice.publicKey) }
    #expect(try !store.hasKey(for: alice.publicKey))
    #expect(try store.signer(for: alice.publicKey) == nil)

    try store.save(alice.accountKey, for: alice.publicKey)
    let signer = try #require(try store.signer(for: alice.publicKey))
    #expect(draft.isSigned(as: try await signer.sign(draft), by: alice.publicKey))
    let list = try alice.encryptedToSelf("[]")
    #expect(try await signer.decryptOwn(list) == "[]")
    #expect(try !store.hasKey(for: bob.publicKey))

    try store.save(alice.accountKey, for: alice.publicKey)
    let kept = try items()
    #expect(kept.count == 1)
    #expect(
      kept.first?[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
    #expect(kept.first?[kSecAttrSynchronizable as String] as? Bool != true)

    try store.remove(for: alice.publicKey)
    #expect(try items().isEmpty)
    #expect(try !store.hasKey(for: alice.publicKey))
    await #expect(throws: AccountKeyError.noKey) { try await signer.sign(draft) }
    await #expect(throws: AccountKeyError.noKey) { try await signer.decryptOwn(list) }
    try store.remove(for: alice.publicKey)
  }

  @Test func theKeyOfAnotherAccountIsRefusedAndReplacesNothing() async throws {
    let store = KeychainKeyStore(service: service)
    defer { try? store.remove(for: alice.publicKey) }
    try store.save(alice.accountKey, for: alice.publicKey)
    #expect(throws: AccountKeyError.wrongAccount) { try store.save(bob.accountKey, for: alice.publicKey) }
    let signer = try #require(try store.signer(for: alice.publicKey))
    #expect(draft.isSigned(as: try await signer.sign(draft), by: alice.publicKey))
  }

  /// What was decrypted before opens at the next launch, until the account is removed; its key is guarded as the
  /// accounts' are.
  @Test func theVaultOfAnAccountIsTheSameUntilItIsRemoved() throws {
    let store = KeychainVaultStore(service: service)
    defer { try? store.remove(for: alice.publicKey) }
    let sealed = try store.vault(for: alice.publicKey).seal(Data("text".utf8), as: "name")
    let relaunched = KeychainVaultStore(service: service)
    #expect(try relaunched.vault(for: alice.publicKey).open(sealed, as: "name") == Data("text".utf8))
    let kept = try items()
    #expect(kept.count == 1)
    #expect(
      kept.first?[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
    #expect(kept.first?[kSecAttrSynchronizable as String] as? Bool != true)
    try store.remove(for: alice.publicKey)
    #expect(try items().isEmpty)
    #expect(try relaunched.vault(for: alice.publicKey).open(sealed, as: "name") == nil)
  }

  /// An item that holds no key of the account signs nothing, and saving the key again repairs it, with the protection
  /// a key has.
  @Test func aDamagedItemSignsNothingUntilTheKeyIsSavedAgain() async throws {
    let store = KeychainKeyStore(service: service)
    defer { try? store.remove(for: alice.publicKey) }
    let damaged: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: alice.publicKey.hex,
      kSecValueData: Data("damaged".utf8), kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlock,
    ]
    try #require(SecItemAdd(damaged as CFDictionary, nil) == errSecSuccess)
    let signer = try #require(try store.signer(for: alice.publicKey))
    await #expect(throws: AccountKeyError.keychain(errSecDecode)) { try await signer.sign(draft) }

    try store.save(alice.accountKey, for: alice.publicKey)
    #expect(draft.isSigned(as: try await signer.sign(draft), by: alice.publicKey))
    let kept = try items()
    #expect(kept.count == 1)
    #expect(
      kept.first?[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
  }

  /// The key a remote signer is talked to with is kept as an account's own key is.
  @Test func aConnectionToASignerIsKeptLikeAKeyAndRemoved() throws {
    let store = KeychainSignerConnectionStore(service: service)
    defer { try? store.remove(for: alice.publicKey) }
    #expect(try store.connection(for: alice.publicKey) == nil)
    let relays = [RelayURL("wss://relay.example.com/one")]
    try store.save(
      SignerConnection(clientKey: bob.accountKey, signer: bob.publicKey, relays: relays), for: alice.publicKey)
    let connection = try #require(try store.connection(for: alice.publicKey))
    #expect(connection.clientKey.publicKey == bob.publicKey && connection.relays == relays)
    let kept = try items()
    #expect(kept.count == 1)
    #expect(
      kept.first?[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
    try store.remove(for: alice.publicKey)
    #expect(try items().isEmpty)
  }

  /// So is the connection to a wallet, whose key can spend money.
  @Test func aConnectionToAWalletIsKeptLikeAKeyAndRemoved() throws {
    let store = KeychainWalletConnectionStore(service: service)
    defer { try? store.remove(for: alice.publicKey) }
    #expect(try store.connection(for: alice.publicKey) == nil)
    let secret = String(repeating: "0", count: 63) + "5"
    let address = "nostr+walletconnect://\(bob.publicKey.hex)?relay=wss://relay.example.com/one&secret=\(secret)"
    var connection = try WalletConnection(address)
    connection.name = "Example Wallet"
    try store.save(connection, for: alice.publicKey)
    let read = try #require(try store.connection(for: alice.publicKey))
    #expect(read.wallet == bob.publicKey && read.name == "Example Wallet" && read.relays == connection.relays)
    let kept = try items()
    #expect(kept.count == 1)
    #expect(
      kept.first?[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
    #expect(kept.first?[kSecAttrSynchronizable as String] as? Bool != true)
    try store.remove(for: alice.publicKey)
    #expect(try items().isEmpty)
  }

  /// So is what lets this phone load pictures through the account's preview server.
  @Test func aSignInWithAPictureServerIsKeptLikeAKeyAndRemoved() throws {
    let store = KeychainMediaServerSignInStore(service: service)
    defer { try? store.remove(for: alice.publicKey) }
    #expect(try store.signIn(for: alice.publicKey) == nil)
    let phone = MediaServerSignIn(server: try #require(MediaServerAddress("media.example.com")))
    let grant = try alice.accountKey.sign(phone.grantDraft(now: 1_700_000_000))
    try store.save(try #require(phone.with(grant: grant, of: alice.publicKey)), for: alice.publicKey)
    let read = try #require(try store.signIn(for: alice.publicKey))
    #expect(read.phone == phone.phone && read.server == phone.server && read.grant?.id == grant.id)
    #expect(try store.signIn(for: bob.publicKey) == nil)
    let kept = try items()
    #expect(kept.count == 1)
    #expect(
      kept.first?[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
    #expect(kept.first?[kSecAttrSynchronizable as String] as? Bool != true)
    try store.remove(for: alice.publicKey)
    #expect(try items().isEmpty)
  }
}
