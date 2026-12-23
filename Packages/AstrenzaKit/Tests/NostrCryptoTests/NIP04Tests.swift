import Crypto
import CryptoExtras
import Foundation
import NostrTestSupport
import Testing

@testable import NostrCrypto

struct NIP04Tests {
  private let signer = TestSigner(label: "nip04")
  private let list = #"[["p","00"],["word","例え"]]"#

  /// `list` as an older client encrypted it, under the unhashed shared x.
  private func parts() throws -> (ciphertext: Data, iv: Data) {
    let iv = Data(0..<16)
    let key = try signer.accountKey.sharedX(with: signer.publicKey)
    return (try AES._CBC.encrypt(Data(list.utf8), using: key, iv: .init(ivBytes: iv)), iv)
  }

  private func payload(_ ciphertext: Data, _ iv: Data) -> String {
    "\(ciphertext.base64EncodedString())?iv=\(iv.base64EncodedString())"
  }

  @Test func decryptsWhatAnOlderClientWrote() throws {
    let (ciphertext, iv) = try parts()
    #expect(try signer.accountKey.decrypt(payload(ciphertext, iv), from: signer.publicKey) == list)
  }

  @Test func refusesAnythingElse() throws {
    let (ciphertext, iv) = try parts()
    let refused: [(payload: String, error: DecryptionError)] = [
      (payload(ciphertext, iv.dropLast()), .invalidLength), (payload(ciphertext, iv + [0]), .invalidLength),
      (payload(ciphertext, Data()), .invalidLength), (payload(ciphertext.dropLast(), iv), .invalidLength),
      (payload(Data(), iv), .invalidLength), (payload(ciphertext.dropLast(16), iv), .invalidPadding),
      ("?iv=?iv=", .invalidBase64), ("!\(payload(ciphertext, iv))", .invalidBase64),
      (String(repeating: "A", count: SecretKey.maximumPayloadLength) + "?iv=", .invalidLength),
    ]
    for (payload, error) in refused {
      #expect(throws: error) { try signer.accountKey.decrypt(payload, from: signer.publicKey) }
    }
  }
}
