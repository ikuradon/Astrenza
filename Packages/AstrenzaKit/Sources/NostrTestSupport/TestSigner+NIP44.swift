import NostrCrypto

#if DEBUG
  extension TestSigner {
    /// `text` as another client leaves it in the private part of the signer's own list: NIP-44 version 2, to its own
    /// key. The nonce is always the same, so a test's events are too.
    public func encryptedToSelf(_ text: String) throws -> String {
      let conversationKey = NIP44.conversationKey(try accountKey.sharedX(with: publicKey))
      return try NIP44.encrypt(text, conversationKey: conversationKey, nonce: [UInt8](repeating: 1, count: 32))
    }
  }
#endif
