/// A page's bytes as UTF-8, which is what `OpenGraph` reads (docs/spec.md, "A post in a list"): pages in Shift_JIS,
/// EUC-JP and ISO-2022-JP are still about, shops among them. The encoding is told in the order the user's preview server
/// tells it: a byte order mark, bytes that are UTF-8, what the header says, what the page's head says, then a guess among
/// the three. What a page says counts only when its bytes can be that: old servers name one encoding for every page.
public enum PageText {
  /// The text of `bytes` in the encoding of that IANA name, with U+FFFD for what is no character in it; nil when there
  /// is no such encoding. The caller's, since the tables are the system's own and this target is built on Linux too.
  public typealias Decoder = (_ charset: String, _ bytes: [UInt8]) -> String?

  /// How much of what is not ASCII may be wrong in the right encoding: sites cut titles within a character.
  private static let fewWrong = 0.1

  /// `charset`: the one in the answer's `Content-Type`, untrusted like the page.
  public static func utf8(_ bytes: [UInt8], charset: String?, decode: Decoder) -> [UInt8] {
    if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { return bytes }
    if let text = utf16(bytes) { return Array(text.utf8) }
    if isUTF8(bytes) {
      // ISO-2022-JP is written in ASCII, so it is UTF-8 as well. Only its escapes tell.
      guard JapaneseEncoding.switchesToKanji(bytes), let text = JapaneseEncoding.iso2022JP.text(of: bytes, decode),
        Share(text).wrong <= fewWrong
      else { return bytes }
      return Array(text.utf8)
    }
    return Array((said(bytes, charset, decode) ?? "").utf8)
  }

  private static func said(_ bytes: [UInt8], _ charset: String?, _ decode: Decoder) -> String? {
    var fallback: String?
    for name in [charset, charsetInHead(bytes)].compactMap({ $0.flatMap(cleaned) }) {
      let japanese = JapaneseEncoding(name: name)
      guard let text = japanese.map({ $0.text(of: bytes, decode) }) ?? decode(name, bytes) else { continue }
      if Share(text).wrong <= fewWrong { return text }
      fallback = fallback ?? text
    }
    let guesses = JapaneseEncoding.allCases.compactMap { encoding in
      encoding.text(of: bytes, decode).map { (text: $0, share: Share($0)) }
    }
    let best = guesses.filter { $0.share.kana > fewWrong }.min { $0.share.wrong < $1.share.wrong }
    return best?.text ?? fallback ?? decode("windows-1252", bytes)
  }

  /// Old servers say it of every page, and nothing is ever wrong in it, so it comes after the guess. Browsers read all of
  /// these names as Windows' one.
  private static let western: Set<String> = [
    "iso-8859-1", "iso8859-1", "latin1", "us-ascii", "ascii", "windows-1252", "cp1252",
  ]

  /// Nil for a name no encoding has, for UTF-8 and UTF-16, which only bytes prove and which were looked for, and for the
  /// Western one.
  private static func cleaned(_ name: String) -> String? {
    let name = name.trimmingASCIIWhitespace().lowercased().filter { $0 != "\"" && $0 != "'" }
    guard !name.isEmpty, name.utf8.count <= 40, !name.hasPrefix("utf"), !name.hasPrefix("unicode") else { return nil }
    return western.contains(name) ? nil : name
  }

  /// `<meta charset="...">` or `<meta http-equiv="Content-Type" content="text/html; charset=...">`. The bytes of a tag
  /// are the same in every encoding a page can name.
  private static func charsetInHead(_ bytes: [UInt8]) -> String? {
    var scanner = HTMLHeadScanner(bytes)
    while let tag = scanner.nextTag() {
      guard case .meta(let attributes) = tag else { continue }
      if let charset = attributes["charset"] { return charset }
      guard attributes["http-equiv"]?.lowercased() == "content-type", let content = attributes["content"] else {
        continue
      }
      for part in content.split(separator: ";") {
        let part = String(part).trimmingASCIIWhitespace()
        if part.lowercased().hasPrefix("charset=") { return String(part.dropFirst("charset=".count)) }
      }
    }
    return nil
  }

  private static func utf16(_ bytes: [UInt8]) -> String? {
    let isLittle = bytes.starts(with: [0xFF, 0xFE])
    guard isLittle || bytes.starts(with: [0xFE, 0xFF]) else { return nil }
    let units = stride(from: 2, to: bytes.count - 1, by: 2).map { index in
      let (first, second) = (UInt16(bytes[index]), UInt16(bytes[index + 1]))
      return isLittle ? second << 8 | first : first << 8 | second
    }
    return String(decoding: units, as: UTF16.self)
  }

  /// Text in another encoding is nearly never UTF-8 by chance.
  private static func isUTF8(_ bytes: [UInt8]) -> Bool {
    let whole = bytes[..<endOfWholeCharacters(bytes)]
    return String(validating: whole, as: UTF8.self) != nil
      || Share(HTMLText.utf8(whole)).wrong <= fewWrong
  }

  /// The end of a load can cut a character, whose bytes say nothing then. Its first one is among the last three, and says
  /// how many it has.
  private static func endOfWholeCharacters(_ bytes: [UInt8]) -> Int {
    guard let first = bytes.suffix(3).lastIndex(where: { $0 >= 0xC0 }) else { return bytes.count }
    let length = bytes[first] >= 0xF0 ? 4 : bytes[first] >= 0xE0 ? 3 : 2
    return bytes.count - first < length ? first : bytes.count
  }

  /// How much of a text beyond ASCII is wrong and how much of it is kana, each from 0 to 1. Halfwidth kana are wrong:
  /// they are what one Japanese encoding looks like when it is read as another.
  private struct Share {
    let wrong: Double
    let kana: Double

    init(_ text: String) {
      var (all, wrong, kana) = (0, 0, 0)
      for scalar in text.unicodeScalars where scalar.value >= 0x80 || scalar.value == 0x1B {
        all += 1
        switch scalar.value {
        // An escape, control characters, private use, halfwidth kana, and what was no character.
        case 0x1B, 0x80...0x9F, 0xE000...0xF8FF, 0xFF61...0xFF9F, 0xFFFD, 0xF0000...: wrong += 1
        case 0x3041...0x30FE: kana += 1
        default: break
        }
      }
      self.wrong = all == 0 ? 0 : Double(wrong) / Double(all)
      self.kana = all == 0 ? 0 : Double(kana) / Double(all)
    }
  }
}
