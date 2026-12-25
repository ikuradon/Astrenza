import Foundation

/// An event's JSON, set in lines to be read (docs/spec.md, "Show event"). The fields stay in the order they came in and
/// numbers and escapes as they were written, so this works on the bytes: a decoder would sort and rewrite them.
struct EventJSON: Hashable, Sendable {
  /// As it was received: what "Copy" copies.
  let raw: String
  /// The lines to show, in pieces: one text of all of them would be measured as a whole.
  let pieces: [String]
  /// Only the start is shown.
  let isCut: Bool

  /// Shown at most, in bytes of the JSON.
  static let limit = 65_536
  private static let pieceLength = 3_000

  init(_ raw: String) {
    self.raw = raw
    var start = Array(raw.utf8.prefix(Self.limit))
    isCut = raw.utf8.count > start.count
    // Not inside a character.
    if isCut { while let last = start.last, last & 0b1100_0000 == 0b1000_0000 { start.removeLast() } }
    if isCut, let last = start.last, last >= 0b1100_0000 { start.removeLast() }
    pieces = Self.pieces(of: Self.visible(EventLines.text(of: start)))
  }

  /// The signs that turn the direction of a text would show the fields after them in another order.
  private static func visible(_ text: String) -> String {
    let turning: Set<Unicode.Scalar> = [
      "\u{061C}", "\u{200E}", "\u{200F}", "\u{202A}", "\u{202B}", "\u{202C}", "\u{202D}", "\u{202E}", "\u{2066}",
      "\u{2067}", "\u{2068}", "\u{2069}",
    ]
    guard text.unicodeScalars.contains(where: turning.contains) else { return text }
    return text.unicodeScalars.map {
      turning.contains($0) ? "\\u" + String($0.value + 0x10000, radix: 16).dropFirst() : String($0)
    }.joined()
  }

  /// Whole lines while they are short.
  private static func pieces(of text: String) -> [String] {
    var pieces: [String] = []
    var rest = text[...]
    while !rest.isEmpty {
      let end = rest.index(rest.startIndex, offsetBy: pieceLength, limitedBy: rest.endIndex) ?? rest.endIndex
      let line = end == rest.endIndex ? nil : rest[..<end].lastIndex(of: "\n")
      pieces.append(String(rest[..<(line ?? end)]))
      rest = rest[(line.map(rest.index(after:)) ?? end)...]
    }
    return pieces
  }
}

/// Sets JSON in lines: a field to a line, and an element to a line where a list holds lists. A tag stays on one.
private struct EventLines {
  private enum Sign {
    static let quote = UInt8(ascii: "\"")
    static let escape = UInt8(ascii: "\\")
    static let comma = UInt8(ascii: ",")
    static let colon = UInt8(ascii: ":")
    static let space = UInt8(ascii: " ")
    static let spaces = Array(" \t\n\r".utf8)
    static let opens = Array("{[".utf8)
    static let closes = Array("}]".utf8)
  }

  /// Below this nothing gets lines of its own: an event is anyone's, and could be nothing but brackets.
  private static let deepest = 4

  private var out: [UInt8] = []
  /// Whether what is open has a line for each of its parts.
  private var open: [Bool] = []
  private var isInText = false
  private var isEscaped = false

  static func text(of bytes: [UInt8]) -> String {
    var lines = EventLines()
    for (index, byte) in bytes.enumerated() {
      if lines.isInText {
        lines.addToText(byte)
      } else if Sign.opens.contains(byte) {
        lines.begin(byte, before: bytes[(index + 1)...].first { !Sign.spaces.contains($0) })
      } else if !Sign.spaces.contains(byte) {
        lines.add(byte)
      }
    }
    return String(validating: lines.out, as: UTF8.self) ?? ""
  }

  private mutating func addToText(_ byte: UInt8) {
    out.append(byte)
    if isEscaped { isEscaped = false } else { (isEscaped, isInText) = (byte == Sign.escape, byte != Sign.quote) }
  }

  private mutating func begin(_ byte: UInt8, before next: UInt8?) {
    out.append(byte)
    let holds = next.map { byte == UInt8(ascii: "{") ? !Sign.closes.contains($0) : Sign.opens.contains($0) } ?? false
    open.append(holds && open.count < Self.deepest)
    if open.last == true { newLine() }
  }

  private mutating func add(_ byte: UInt8) {
    if Sign.closes.contains(byte), open.popLast() == true { newLine() }
    out.append(byte)
    switch byte {
    case Sign.comma: if open.last == true { newLine() } else { out.append(Sign.space) }
    case Sign.colon: out.append(Sign.space)
    default: isInText = byte == Sign.quote
    }
  }

  private mutating func newLine() {
    out.append(UInt8(ascii: "\n"))
    out += Array(repeating: Sign.space, count: 2 * open.count)
  }
}
