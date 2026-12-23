import Foundation
import NostrCrypto
import NostrKit

#if DEBUG
  extension TestSigner {
    /// `text` as another client leaves it in the private part of the signer's own list: NIP-44 version 2, to its own
    /// key. The nonce is always the same, so a test's events are too.
    public func encryptedToSelf(_ text: String) throws -> String {
      let conversationKey = NIP44.conversationKey(try accountKey.sharedX(with: publicKey))
      return try NIP44.encrypt(text, conversationKey: conversationKey, nonce: [UInt8](repeating: 1, count: 32))
    }
  }

  extension TestSigner {
    /// A direct message as older apps wrote it (NIP-04, kind 4).
    public func oldMessage(_ text: String, to person: PublicKey, createdAt: Int64) throws -> Event {
      let content = try NIP04.encrypt(text, key: accountKey.sharedX(with: person), iv: Data(0..<16))
      return sign(createdAt: createdAt, kind: 4, tags: [["p", person.hex]], content: content)
    }
  }

  extension TestSigner: AccountSigner {
    public func sign(_ draft: EventDraft) async throws -> Event { try accountKey.sign(draft) }

    public func decryptOwn(_ payload: String) async throws -> String {
      try accountKey.decrypt(payload, from: publicKey)
    }

    public func encrypt(_ text: String, to person: PublicKey) async throws -> String {
      try accountKey.encryptNIP44(text, to: person)
    }

    public func decrypt(_ payload: String, from person: PublicKey) async throws -> String {
      try accountKey.decrypt(payload, from: person)
    }
  }
#endif
