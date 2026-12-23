import Crypto
import Foundation
import NostrKit
import NostrTestSupport
import Testing

@testable import NostrCrypto

/// The official NIP-44 vectors (see `Fixtures/README.md`), as far as decryption needs them.
struct NIP44Tests {
  private static let file = Result { try NIP44VectorFile.load() }

  @Test func derivesTheOfficialKeysAndPaddingLengths() throws {
    let valid = try Self.file.get().v2.valid
    #expect(valid.getConversationKey.count == 8 && valid.calcPaddedLen.count == 24)
    for row in valid.getConversationKey {
      let shared = try secretKey(row.sec1).sharedX(with: #require(PublicKey(hex: row.pub2)))
      #expect(hex(NIP44.conversationKey(shared)) == row.conversationKey)
    }
    let messages = valid.getMessageKeys
    for row in messages.keys {
      let keys = NIP44.messageKeys(try symmetricKey(messages.conversationKey), nonce: try bytes(row.nonce))
      #expect(hex(keys.cipher) == row.chachaKey && Hex.encode(keys.nonce) == row.chachaNonce)
      #expect(hex(keys.mac) == row.hmacKey)
    }
    for row in valid.calcPaddedLen { #expect(NIP44.paddedLength(row[0]) == row[1]) }
  }

  @Test func refusesTheOfficialInvalidKeys() throws {
    let rows = try Self.file.get().v2.invalid.getConversationKey
    #expect(rows.count == 8)
    for row in rows {
      // Either the secret key is none, or the public key is no point on the curve.
      guard let key = SecretKey(bytes: try bytes(row.sec1)) else { continue }
      let other = try #require(PublicKey(hex: row.pub2))
      #expect(throws: DecryptionError.invalidPublicKey) { try key.sharedX(with: other) }
    }
  }

  @Test func decryptsTheOfficialPayloadsFromBothSides() throws {
    let rows = try Self.file.get().v2.valid.encryptDecrypt
    #expect(rows.count == 10)
    for row in rows {
      let (one, other) = (try secretKey(row.sec1), try secretKey(row.sec2))
      #expect(try one.decrypt(row.payload, from: other.publicKey) == row.plaintext)
      #expect(try other.decrypt(row.payload, from: one.publicKey) == row.plaintext)
      let written = try TestSigner.nip44Payload(
        row.plaintext, conversationKey: symmetricKey(row.conversationKey), nonce: bytes(row.nonce))
      #expect(written == row.payload, "the test signer encrypts as published")
    }
  }

  @Test func refusesTheOfficialInvalidPayloadsForTheirReason() throws {
    let rows = try Self.file.get().v2.invalid.decrypt
    #expect(rows.count == 12)
    let reasons: [(note: String, error: DecryptionError)] = [
      ("unknown encryption version", .unsupportedVersion), ("invalid base64", .invalidBase64),
      ("invalid MAC", .invalidMAC), ("invalid padding", .invalidPadding), ("invalid payload length", .invalidLength),
    ]
    for row in rows {
      let reason = try #require(reasons.first { row.note.hasPrefix($0.note) })
      let key = try symmetricKey(row.conversationKey)
      #expect(throws: reason.error, "\(row.note)") { try NIP44.decrypt(row.payload, conversationKey: key) }
    }
  }

  /// A list of some 900 people is as long as the length's two bytes can say; longer ones have it in four.
  @Test func decryptsTextsOnBothSidesOfTheLongerLength() throws {
    let long = try Self.file.get().extendedLengthPrefix
    let key = try symmetricKey(long.conversationKey)
    #expect(long.messages.map(\.repeat) == [65_535, 65_536, 65_537])
    for row in long.messages {
      let text = String(repeating: long.pattern, count: row.repeat)
      let payload = try TestSigner.nip44Payload(text, conversationKey: key, nonce: bytes(long.nonce))
      #expect(Hex.encode(Array(Crypto.SHA256.hash(data: Data(payload.utf8)))) == row.payloadSha256)
      #expect(try NIP44.decrypt(payload, conversationKey: key) == text)
    }
  }

  /// A payload cut off anywhere, or longer than is read, is refused and does not crash.
  @Test func refusesAPayloadOfAnyOtherLength() throws {
    let signer = TestSigner(label: "nip44-lengths")
    let payload = try signer.encryptedToSelf(#"[["word","example"]]"#)
    #expect(try signer.accountKey.decrypt(payload, from: signer.publicKey) == #"[["word","example"]]"#)
    let tooLong = String(repeating: "A", count: SecretKey.maximumPayloadLength + 4)
    for text in (0..<payload.count).map({ String(payload.prefix($0)) }) + [tooLong] {
      #expect(throws: DecryptionError.self) { try signer.accountKey.decrypt(text, from: signer.publicKey) }
    }
  }

  private func bytes(_ hex: String) throws -> [UInt8] { try #require(Hex.decode(hex)) }
  private func symmetricKey(_ hex: String) throws -> SymmetricKey { SymmetricKey(data: try bytes(hex)) }
  private func secretKey(_ hex: String) throws -> SecretKey { try #require(SecretKey(bytes: bytes(hex))) }
  private func hex(_ key: SymmetricKey) -> String { key.withUnsafeBytes { Hex.encode(Array($0)) } }
}
