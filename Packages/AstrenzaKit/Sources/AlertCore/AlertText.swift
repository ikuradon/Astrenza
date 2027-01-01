import HomeTimeline
import NostrKit
import ZapCore

/// The words of somebody under a notification: one line without anything that could reorder it. Nothing is loaded for
/// it.
public enum AlertText: Hashable, Sendable {
  case text(String)
  /// The post is behind a content warning: its reason, if it has one, and nothing of the post.
  case warning(String?)
  /// The post is nothing but the address of an article, which nobody looks up for a notification.
  case article

  static let limit = 200
  /// One character can carry any number of marks.
  static let byteLimit = 2_000

  /// Nil without anything to see.
  public init?(_ words: String) {
    // More than is shown: what is taken out of it does not count.
    guard let line = ShownText.line(words, limit: 4 * Self.limit) else { return nil }
    let text = Self.cut(String(String.UnicodeScalarView(line.unicodeScalars.filter { $0 != "\u{FFFD}" })))
    guard text.unicodeScalars.contains(where: { !$0.properties.isDefaultIgnorableCodePoint }) else { return nil }
    self = .text(text)
  }

  /// What a row shows of the post's text, with names where it names people.
  init?(_ post: Event, name: (PublicKey) -> String) {
    if let warning = post.contentWarning {
      self = .warning(warning.reason.flatMap { ShownText.line($0, limit: 100) })
      return
    }
    let shown = HomePost(event: post)
    if let shown, shown.runs.isEmpty, shown.quote?.address != nil {
      self = .article
      return
    }
    if let title = shown?.article?.title {
      self.init(title)
      return
    }
    let words = (shown?.runs ?? []).map { run in
      switch run {
      case .text(let text), .hashtag(let text): text
      case .emoji(let shortcode, _): CustomEmoji.person(named: shortcode).map { "@\(name($0))" } ?? ":\(shortcode):"
      case .link(let label, _): label
      case .mention(let person): "@\(name(person))"
      case .note(.id(let id), _): Self.short(.note(id))
      case .note(.address(let address), _): Self.short(.naddr(AddressPointer(coordinate: address)))
      }
    }
    self.init(words.joined())
  }

  static func short(_ entity: NIP19Entity) -> String {
    guard let code = try? entity.bech32() else { return "" }
    return "\(code.prefix(12))…\(code.suffix(4))"
  }

  private static func cut(_ line: String) -> String {
    var (kept, count, bytes) = ("", 0, 0)
    for character in line {
      (count, bytes) = (count + 1, bytes + character.utf8.count)
      guard count <= limit, bytes <= byteLimit else { return kept + "…" }
      kept.append(character)
    }
    return kept
  }
}
