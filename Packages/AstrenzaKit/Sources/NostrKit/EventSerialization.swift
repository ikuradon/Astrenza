/// Writes the `[0,<pubkey>,<created_at>,<kind>,<tags>,<content>]` array that event ids hash: NIP-01 exactly, or the
/// `JSON.stringify` form that differs only in how it writes control characters.
struct SerializationWriter {
  /// False for NIP-01 (only the seven listed escapes, every other byte verbatim). True for `JSON.stringify`, which
  /// also writes U+0000 to U+001F outside those seven as lowercase `\u00XX`. DEL and everything above stay verbatim
  /// in both.
  let escapesUnlistedControlCharacters: Bool

  func serialize(pubkey: PublicKey, createdAt: Int64, kind: Int, tags: [Tag], content: String) -> [UInt8] {
    var output: [UInt8] = []
    output.reserveCapacity(content.utf8.count + 128 + tags.count * 80)
    output.append(contentsOf: Array("[0,\"".utf8))
    output.append(contentsOf: Array(pubkey.hex.utf8))
    output.append(contentsOf: Array("\",\(createdAt),\(kind),[".utf8))
    for (tagOffset, tag) in tags.enumerated() {
      if tagOffset > 0 { output.append(UInt8(ascii: ",")) }
      output.append(UInt8(ascii: "["))
      for (fieldOffset, field) in tag.fields.enumerated() {
        if fieldOffset > 0 { output.append(UInt8(ascii: ",")) }
        append(field, to: &output)
      }
      output.append(UInt8(ascii: "]"))
    }
    output.append(contentsOf: Array("],".utf8))
    append(content, to: &output)
    output.append(UInt8(ascii: "]"))
    return output
  }

  private static let hexDigits = Array("0123456789abcdef".utf8)

  private func append(_ string: String, to output: inout [UInt8]) {
    output.append(UInt8(ascii: "\""))
    for byte in string.utf8 {
      switch byte {
      case 0x0A: output.append(contentsOf: [0x5C, UInt8(ascii: "n")])
      case 0x22: output.append(contentsOf: [0x5C, 0x22])
      case 0x5C: output.append(contentsOf: [0x5C, 0x5C])
      case 0x0D: output.append(contentsOf: [0x5C, UInt8(ascii: "r")])
      case 0x09: output.append(contentsOf: [0x5C, UInt8(ascii: "t")])
      case 0x08: output.append(contentsOf: [0x5C, UInt8(ascii: "b")])
      case 0x0C: output.append(contentsOf: [0x5C, UInt8(ascii: "f")])
      case 0x00...0x1F where escapesUnlistedControlCharacters:
        output.append(contentsOf: Array("\\u00".utf8))
        output.append(contentsOf: [Self.hexDigits[Int(byte >> 4)], Self.hexDigits[Int(byte & 0x0F)]])
      default: output.append(byte)
      }
    }
    output.append(UInt8(ascii: "\""))
  }

  /// U+0000 to U+001F other than the seven NIP-01 escapes: the only bytes on which the two forms differ.
  static func isUnlistedControlCharacter(_ byte: UInt8) -> Bool {
    byte <= 0x1F && ![0x08, 0x09, 0x0A, 0x0C, 0x0D].contains(byte)
  }
}

extension Event {
  /// True when the content or a tag contains a control character (U+0000 to U+001F) that NIP-01 does not list among
  /// its escapes. Only then does `jsonStringifySerialization` differ from `canonicalSerialization`.
  public var containsUnlistedControlCharacters: Bool {
    let contains = { (string: String) in string.utf8.contains(where: SerializationWriter.isUnlistedControlCharacter) }
    return contains(content) || tags.contains { $0.fields.contains(where: contains) }
  }

  /// The serialization `JSON.stringify` gives, which nostr-tools and other implementations hash: the NIP-01 form with
  /// the unlisted control characters written as lowercase `\u00XX` and nothing else changed. Not the NIP-01 id
  /// preimage; it exists only for the compatibility path of event verification (decision 0003, "Event ids").
  public var jsonStringifySerialization: [UInt8] {
    SerializationWriter(escapesUnlistedControlCharacters: true).serialize(
      pubkey: pubkey, createdAt: createdAt, kind: kind, tags: tags, content: content)
  }
}
