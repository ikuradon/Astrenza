import Foundation
import Testing

@testable import NostrCrypto

/// One row of the official BIP-340 `test-vectors.csv` (see `Fixtures/README.md`).
struct BIP340Vector: Sendable, CustomTestStringConvertible {
  let index: Int
  let secretKey: [UInt8]?
  let publicKey: [UInt8]
  let auxRand: [UInt8]?
  let message: [UInt8]
  let signature: [UInt8]
  let expected: Bool
  let comment: String

  var testDescription: String { "vector \(index)\(comment.isEmpty ? "" : ": \(comment)")" }

  static let fileURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("Fixtures/bip340-test-vectors.csv")

  /// All rows; a row that cannot be read fails the load, so no vector is silently skipped.
  static let all: [BIP340Vector] = {
    guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return [] }
    let lines = text.split(whereSeparator: \.isNewline).dropFirst()
    return lines.compactMap { line in
      let fields = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
      guard fields.count == 8, let index = Int(fields[0]), let publicKey = bytes(fields[2]),
        let message = bytes(fields[4]), let signature = bytes(fields[5]),
        fields[6] == "TRUE" || fields[6] == "FALSE"
      else { return nil }
      return BIP340Vector(
        index: index, secretKey: bytes(fields[1]).flatMap { $0.isEmpty ? nil : $0 }, publicKey: publicKey,
        auxRand: bytes(fields[3]).flatMap { $0.isEmpty ? nil : $0 }, message: message, signature: signature,
        expected: fields[6] == "TRUE", comment: fields[7])
    }
  }()

  /// The CSV uses uppercase hex.
  static func bytes(_ hex: String) -> [UInt8]? {
    let digits = Array(hex.lowercased())
    guard digits.count.isMultiple(of: 2) else { return nil }
    return stride(from: 0, to: digits.count, by: 2).map { UInt8(String(digits[$0...($0 + 1)]), radix: 16) }
      .reduce(into: [UInt8]?.some([])) { result, byte in
        guard let byte else {
          result = nil
          return
        }
        result?.append(byte)
      }
  }
}

struct BIP340VectorTests {
  /// The file has 19 rows (indices 0-18): 9 valid signatures and 10 that must fail. Every row must parse.
  @Test func allRowsLoad() {
    #expect(BIP340Vector.all.count == 19)
    #expect(BIP340Vector.all.map(\.index) == Array(0...18))
    #expect(BIP340Vector.all.filter(\.expected).count == 9)
    #expect(BIP340Vector.all.filter { !$0.expected }.count == 10)
  }

  /// Every row, including the ones that must fail and the messages of 0, 1, 17 and 100 bytes (rows 15-18), runs
  /// through the verifier: P256K verifies messages of any length.
  @Test(arguments: BIP340Vector.all)
  func verification(_ vector: BIP340Vector) {
    #expect(
      Schnorr.isValid(signature: vector.signature, message: vector.message, publicKey: vector.publicKey)
        == vector.expected)
  }

  @Test func wrongLengthsAreInvalid() throws {
    let vector = try #require(BIP340Vector.all.first)
    #expect(Schnorr.isValid(signature: vector.signature, message: vector.message, publicKey: vector.publicKey))
    #expect(
      !Schnorr.isValid(
        signature: Array(vector.signature.dropLast()), message: vector.message, publicKey: vector.publicKey))
    #expect(!Schnorr.isValid(signature: vector.signature + [0], message: vector.message, publicKey: vector.publicKey))
    #expect(
      !Schnorr.isValid(
        signature: vector.signature, message: vector.message, publicKey: Array(vector.publicKey.dropLast())))
    #expect(!Schnorr.isValid(signature: vector.signature, message: vector.message + [0], publicKey: vector.publicKey))
    #expect(!Schnorr.isValid(signature: [], message: [], publicKey: []))
  }
}
