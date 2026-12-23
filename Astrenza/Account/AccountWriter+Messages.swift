import NostrCrypto

/// What direct messages need of the account's key (docs/spec.md, "Direct messages").
extension AccountWriter {
  /// Writes and reads the account's messages, wherever its key is; nil without one, and while the Keychain cannot be
  /// asked.
  var cipher: (any AccountSigner)? { try? backend.keys.signer(for: account) }
}
