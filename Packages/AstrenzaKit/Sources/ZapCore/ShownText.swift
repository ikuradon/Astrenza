import Foundation
import RelayCore

/// Words of a server or a wallet, which are anybody's: one short line, without the characters that would reorder what is
/// around it.
public enum ShownText {
  public static func line(_ text: String, limit: Int = 200) -> String? {
    let words = text.prefix(limit).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    let line = RelayURL.displayForm(of: words)
    return line.isEmpty ? nil : line
  }
}
