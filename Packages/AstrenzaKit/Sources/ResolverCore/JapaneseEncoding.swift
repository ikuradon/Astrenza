/// The three encodings old Japanese pages are written in. All three number the characters of one table, so the other two
/// are written anew as Shift_JIS and read as that: Windows' Shift_JIS has the signs that shops put into their titles (①,
/// ㈱, ㎝), and Foundation's EUC-JP reads others in their place.
enum JapaneseEncoding: CaseIterable {
  case shiftJIS
  case eucJP
  case iso2022JP

  /// `name` in lower case, as pages write it.
  init?(name: String) {
    switch name {
    case "shift_jis", "shift-jis", "sjis", "x-sjis", "ms_kanji", "csshiftjis", "windows-31j", "ms932", "cp932":
      self = .shiftJIS
    case "euc-jp", "eucjp", "x-euc-jp", "x-euc", "cseucpkdfmtjapanese": self = .eucJP
    case "iso-2022-jp", "csiso2022jp": self = .iso2022JP
    default: return nil
    }
  }

  func text(of bytes: [UInt8], _ decode: PageText.Decoder) -> String? {
    let shiftJIS =
      switch self {
      case .shiftJIS: bytes
      case .eucJP: Self.fromEUC(bytes)
      case .iso2022JP: Self.fromISO2022(bytes)
      }
    return decode("windows-31j", shiftJIS)
  }

  /// Whether an escape of ISO-2022-JP is in there that begins a stretch of kanji.
  static func switchesToKanji(_ bytes: [UInt8]) -> Bool {
    zip(bytes, bytes.dropFirst()).contains { $0 == 0x1B && $1 == UInt8(ascii: "$") }
  }

  /// No character of Shift_JIS begins with it: it stands for what was wrong.
  private static let wrong: UInt8 = 0xFF

  private static func fromEUC(_ bytes: [UInt8]) -> [UInt8] {
    var result: [UInt8] = []
    result.reserveCapacity(bytes.count)
    var index = 0
    while index < bytes.count {
      let (byte, next) = (bytes[index], index + 1 < bytes.count ? bytes[index + 1] : 0)
      switch (byte, next) {
      case (..<0x80, _):
        result.append(byte)
        index += 1
      case (0x8E, 0xA1...0xDF):
        result.append(next)
        index += 2
      case (0xA1...0xFE, 0xA1...0xFE):
        append(row: byte & 0x7F, column: next & 0x7F, to: &result)
        index += 2
      case (0x8F, 0xA1...0xFE):
        // Of a second table, with rare characters, which Shift_JIS does not have.
        result.append(wrong)
        index += 3
      default:
        result.append(wrong)
        index += 1
      }
    }
    return result
  }

  /// What the bytes after an escape of ISO-2022-JP mean.
  private enum Table {
    case ascii
    case kanji
    case kana

    /// By the two bytes after the escape.
    init?(_ first: UInt8, _ second: UInt8) {
      switch (first, second) {
      case (UInt8(ascii: "$"), UInt8(ascii: "@")), (UInt8(ascii: "$"), UInt8(ascii: "B")): self = .kanji
      case (UInt8(ascii: "("), UInt8(ascii: "B")), (UInt8(ascii: "("), UInt8(ascii: "J")): self = .ascii
      case (UInt8(ascii: "("), UInt8(ascii: "I")): self = .kana
      default: return nil
      }
    }
  }

  private static func fromISO2022(_ bytes: [UInt8]) -> [UInt8] {
    var result: [UInt8] = []
    result.reserveCapacity(bytes.count)
    var (table, index) = (Table.ascii, 0)
    while index < bytes.count {
      let byte = bytes[index]
      if byte == 0x1B, index + 2 < bytes.count, let next = Table(bytes[index + 1], bytes[index + 2]) {
        table = next
        index += 3
        continue
      }
      index += 1
      switch table {
      case .kanji where 0x21...0x7E ~= byte && index < bytes.count && 0x21...0x7E ~= bytes[index]:
        append(row: byte, column: bytes[index], to: &result)
        index += 1
      case .kana where 0x21...0x5F ~= byte: result.append(byte + 0x80)
      case .ascii where byte < 0x80, _ where byte < 0x21: result.append(byte)
      default: result.append(wrong)
      }
    }
    return result
  }

  /// A character by its row and column, both from 0x21 to 0x7E: Shift_JIS puts two rows under one first byte.
  private static func append(row: UInt8, column: UInt8, to result: inout [UInt8]) {
    let first = (row - 0x21) / 2 + 0x81
    result.append(first > 0x9F ? first + 0x40 : first)
    result.append(row % 2 == 0 ? column + 0x7E : column + (column >= 0x60 ? 0x20 : 0x1F))
  }
}
