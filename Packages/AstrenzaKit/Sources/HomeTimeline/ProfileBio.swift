import Foundation
import NostrKit

/// What somebody says of themselves, as their profile and the card of a long press on their picture draw it: with its
/// links, its hashtags and the people and posts it names (docs/spec.md, "Profile").
public struct ProfileBio: Hashable, Sendable {
  /// As written but for blank lines around it, at most its first `characterCap` Unicode scalars, and then not ending
  /// inside a word or an address.
  public let text: String
  public let runs: [HomeTextRun]
  /// The people it names, `HomePost.maximumMentions` at most, each once: their names are looked up, not their pictures,
  /// since anybody can write a biography.
  public let mentions: [PublicKey]
  /// The custom emoji it draws, by shortcode (`HomeEmojiText.drawn`).
  public let emoji: [String: String]
  /// Of `mentions`, those whose names are known.
  public internal(set) var names: [PublicKey: String] = [:]

  /// A bio is untrusted and has no bound but a relay's message size, and the header lays it out at every draw (to know
  /// whether "more" shows) and in full when open. Counted in Unicode scalars, not characters: one character can hold
  /// any number of combining marks.
  public static let characterCap = 4_000

  public init(_ written: String = "", emoji all: [String: String] = [:]) {
    let written = written.drop(while: \.isWhitespace).unicodeScalars
    let start = written.prefix(Self.characterCap)
    let kept = start.endIndex < written.endIndex ? Substring(start).wholeWords : Substring(start)
    let text = kept.trimmingCharacters(in: .whitespacesAndNewlines)
    self.text = text
    emoji = HomeEmojiText.drawn(in: text, emoji: all)
    runs = HomeTextRun.runs(of: text, emoji: emoji)
    mentions = HomePost.mentions(in: runs)
  }
}

extension Substring {
  /// The start of a longer text without the word or the address it ends inside of: half a link would lead somewhere
  /// else. Japanese has no spaces, and any of its letters ends a word here. All of it when it is one word.
  public var wholeWords: Substring {
    guard let end = lastIndex(where: { $0.isWhitespace || !$0.isASCII }) else { return self }
    return self[...end]
  }
}

extension HomeTextRun {
  /// The website a profile names (kind 0, `website`), as a link of a text: `nil` unless it is a web address. Many write
  /// it without `https://`.
  static func website(_ written: String?) -> HomeTextRun? {
    guard var text = written?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
      text.utf8.count <= 2_000, !text.contains(where: \.isWhitespace)
    else { return nil }
    if !text.contains("://") {
      let host = text.prefix { !"/?#".contains($0) }
      guard host.contains("."), host.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." }) else {
        return nil
      }
      text = "https://" + text
    }
    // What is shown is what opens: letters that look like others, or turn the text around, are escaped in both.
    guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()),
      url.host(percentEncoded: true)?.isEmpty == false
    else { return nil }
    return .link(label: linkLabel(url.absoluteString), url: url.absoluteString)
  }
}
