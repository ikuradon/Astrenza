import AccountKeys
import NostrCrypto
import NostrKit
import RemoteSigner

/// What an account can write with: its private key on this device, or a signer that has it.
enum SigningCredential {
  case key(SecretKey)
  case signer(PairedSigner)

  var account: PublicKey {
    switch self {
    case .key(let key): key.publicKey
    case .signer(let paired): paired.account
    }
  }
}

extension AccountBackend {
  /// Keeps what signs for the account, in place of what did. An account never has both: its own key takes the place of a
  /// signer, and an account whose key is here takes none.
  func keep(_ credential: SigningCredential, for account: PublicKey) throws(AccountKeyError) {
    guard credential.account == account else { throw .wrongAccount }
    switch credential {
    case .key(let key):
      try keys.save(key, for: account)
      try connections.remove(for: account)
    case .signer(let paired):
      if try !keys.hasKey(for: account) { try connections.save(paired.connection, for: account) }
    }
  }

  /// Forgets the account's key and its connection to a signer, with everything secret in it.
  func forgetCredentials(of account: PublicKey) throws(AccountKeyError) {
    try keys.remove(for: account)
    try connections.remove(for: account)
  }
}

extension AccountWriter.Signing {
  /// What signs for the account; nil when nothing does, or the Keychain could not be asked.
  nonisolated init?(of account: PublicKey, keys: any AccountKeyStore, connections: any SignerConnectionStore) {
    if (try? keys.hasKey(for: account)) == true {
      self = .key
    } else if (try? connections.connection(for: account)) != nil {
      self = .remote
    } else {
      return nil
    }
  }
}
