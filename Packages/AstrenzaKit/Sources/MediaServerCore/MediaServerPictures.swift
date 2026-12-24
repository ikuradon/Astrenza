import Foundation
import ResolverCore

/// Pictures the server is asked about in one question, ahead of them (`POST /v1/facts`): how large each is and how it
/// looks blurred. It answers soon with what it knows by then, and fetches the others meanwhile.
public struct MediaServerPictures: Hashable, Sendable {
  /// It takes no more at once, and 128 KiB.
  public static let most = 50
  /// How long it may look before it answers. Nobody waits for the answer, but later ones come after it.
  private static let milliseconds = 300

  let addresses: [String]

  /// Nil when the server fetches nothing from any of these addresses. Those past `most` are left out, and those that
  /// JSON writes longer than they are: no real address has such a character, and fifty made of them are a question the
  /// server refuses.
  public init?(addresses: [String]) {
    self.addresses = Array(addresses.filter { Self.isPlain($0) && MediaServerAddress.fetches($0) }.prefix(Self.most))
    if self.addresses.isEmpty { return nil }
  }

  private static func isPlain(_ address: String) -> Bool {
    address.utf8.allSatisfy { $0 > 0x20 && $0 != UInt8(ascii: "\"") && $0 != UInt8(ascii: "\\") }
  }

  var question: Data? {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    encoder.keyEncodingStrategy = .convertToSnakeCase
    return try? encoder.encode(Question(pictures: addresses, waitMs: Self.milliseconds))
  }

  private struct Question: Encodable {
    let pictures: [String]
    let waitMs: Int
  }

  private struct Answer: Decodable {
    let pictures: [String: Fact]
  }

  private struct Fact: Decodable {
    let width: Int?
    let height: Int?
    let blurhash: String?
  }

  /// What an answer says of the pictures that were asked about, as untrusted as the pictures: one without a size says
  /// nothing. Nil when the answer is not a preview server's.
  public func facts(in body: Data) -> [String: PictureFacts]? {
    guard let said = try? JSONDecoder().decode(Answer.self, from: body).pictures else { return nil }
    return addresses.reduce(into: [:]) { facts, address in
      guard let fact = said[address], let size = PictureSize(scaling: fact.width ?? 0, fact.height ?? 0) else { return }
      facts[address] = PictureFacts(size: size, blurhash: fact.blurhash.flatMap(Blurhash.init))
    }
  }
}
