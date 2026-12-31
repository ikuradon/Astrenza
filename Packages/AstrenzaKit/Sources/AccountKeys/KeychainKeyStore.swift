// iOS only, though the package also builds on macOS: there its tests run on a developer's Mac, and code that is not
// compiled cannot reach that Mac's own keychain. The app's unit tests run this in the simulator (`AccountKeyStoreTests`).
#if os(iOS)
  import Foundation
  import NostrCrypto
  import NostrKit
  import Security

  /// The accounts' keys in the device's Keychain (`KeychainItems`).
  public struct KeychainKeyStore: AccountKeyStore {
    public static let defaultService = "io.github.ikuradon.astrenza.account-key"
    private let items: KeychainItems

    /// `service` names the items: tests use one of their own.
    public init(service: String = Self.defaultService) {
      items = KeychainItems(service: service)
    }

    public func save(_ key: SecretKey, for account: PublicKey) throws(AccountKeyError) {
      guard key.publicKey == account else { throw .wrongAccount }
      try items.save(Data(key.bytes), for: account)
    }

    public func hasKey(for account: PublicKey) throws(AccountKeyError) -> Bool { try items.has(account) }

    public func signer(for account: PublicKey) throws(AccountKeyError) -> (any AccountSigner)? {
      try hasKey(for: account) ? KeychainSigner(publicKey: account, store: self) : nil
    }

    /// That there is one can be asked on a locked device too.
    public func canSign(for account: PublicKey) -> Bool { (try? key(of: account)) != nil }

    public func remove(for account: PublicKey) throws(AccountKeyError) { try items.remove(account) }

    /// The account's key; only `KeychainSigner` and `canSign` ask for it, and drop it at once.
    fileprivate func key(of account: PublicKey) throws(AccountKeyError) -> SecretKey {
      guard let data = try items.data(of: account) else { throw .noKey }
      guard let key = SecretKey(bytes: Array(data)), key.publicKey == account else { throw .keychain(errSecDecode) }
      return key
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
