import Foundation

/// `Fixtures/nip44-vectors.json`, with the names it uses. A row that lacks a field fails the load.
struct NIP44VectorFile: Decodable, Sendable {
  let v2: Vectors
  let extendedLengthPrefix: LongMessages

  struct Vectors: Decodable, Sendable {
    let valid: NIP44ValidVectors
    let invalid: NIP44InvalidVectors
  }

  struct LongMessages: Decodable, Sendable {
    let conversationKey, nonce, pattern: String
    let messages: [NIP44LongMessage]
  }

  /// Every text that is too long to be written out, in the shape of `encrypt_decrypt_long_msg`.
  var longPayloads: [NIP44LongPayload] {
    let long = extendedLengthPrefix
    return v2.valid.encryptDecryptLongMsg
      + long.messages.map {
        NIP44LongPayload(
          conversationKey: long.conversationKey, nonce: long.nonce, pattern: long.pattern, repeat: $0.repeat,
          payloadSha256: $0.payloadSha256)
      }
  }

  static func load() throws -> NIP44VectorFile {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("Fixtures/nip44-vectors.json")
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return try decoder.decode(NIP44VectorFile.self, from: Data(contentsOf: url))
  }
}

struct NIP44ValidVectors: Decodable, Sendable {
  let getConversationKey: [ConversationKey]
  let getMessageKeys: MessageKeys
  let calcPaddedLen: [[Int]]
  let encryptDecrypt: [Payload]
  let encryptDecryptLongMsg: [NIP44LongPayload]

  struct ConversationKey: Decodable, Sendable { let sec1, pub2, conversationKey: String }
  struct MessageKeys: Decodable, Sendable {
    let conversationKey: String
    let keys: [NIP44MessageKeys]
  }
  struct Payload: Decodable, Sendable { let sec1, sec2, conversationKey, nonce, plaintext, payload: String }
}

struct NIP44InvalidVectors: Decodable, Sendable {
  let getConversationKey: [Keys]
  let decrypt: [Payload]

  struct Keys: Decodable, Sendable { let sec1, pub2: String }
  struct Payload: Decodable, Sendable { let conversationKey, payload, note: String }
}

struct NIP44MessageKeys: Decodable, Sendable { let nonce, chachaKey, chachaNonce, hmacKey: String }

struct NIP44LongPayload: Decodable, Sendable {
  let conversationKey, nonce, pattern: String
  let `repeat`: Int
  let payloadSha256: String
}

struct NIP44LongMessage: Decodable, Sendable {
  let `repeat`: Int
  let payloadSha256: String
}
