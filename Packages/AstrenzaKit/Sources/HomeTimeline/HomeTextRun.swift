import ContentParser
import NostrKit

/// A run of a text as a row draws it: plain text, an emoji (NIP-30) drawn as a picture the size of a glyph, or one of
/// the parts of a post's text that a tap or a colour sets apart (docs/spec.md, "A post in a list").
public enum HomeTextRun: Hashable, Sendable {
  case text(String)
  case emoji(shortcode: String, url: String)
  /// A web link, shortened to its host and the start of its path; or the address of something the app has no page for, such
  /// as a list's, shortened like a person's key, whose page on the web shows what it names.
  case link(label: String, url: String)
  /// A person: drawn as `@name` once their profile is stored (`HomePost.mentionNames`), else as a short key.
  case mention(PublicKey)
  /// A referenced post that is not the quote card's, or an article, and where it may be found.
  case note(PostName, hints: NoteHints = NoteHints())
  /// As written, with its `#`.
  case hashtag(String)
}

/// A stretch of a post's text, or the quote card that stands between two (docs/spec.md, "A post in a list").
public enum HomeTextBlock: Hashable, Sendable {
  case text([HomeTextRun])
  case quote(PostName)

  /// The blocks of a parsed content (`NoteContent.displayBlocks`), in order.
  static func blocks(of content: NoteContent) -> [HomeTextBlock] {
    content.displayBlocks.map { block in
      switch block {
      case .text(let parts): .text(HomeTextRun.runs(of: parts))
      case .quote(let post): .quote(post)
      }
    }
  }
}

extension HomeTextRun {
  /// The runs of a parsed content (`NoteContent.displayParts`), in order.
  static func runs(of content: NoteContent) -> [HomeTextRun] {
    runs(of: content.displayParts)
  }

  fileprivate static func runs(of parts: [DisplayPart]) -> [HomeTextRun] { runs(of: parts.map { ($0.kind, $0.text) }) }

  /// The runs of a text nothing is drawn beside, such as a message: its pictures' links and every reference stay in it.
  public static func runs(of text: String, emoji: [String: String] = [:]) -> [HomeTextRun] {
    let content = NoteContent(text, context: ContentContext(emoji: emoji))
    return runs(of: content.parts.map { ($0.kind, String(content.text[$0.range])) })
  }

  private static func runs(of parts: [(ContentPart.Kind, String)]) -> [HomeTextRun] {
    var runs: [HomeTextRun] = []
    for (kind, text) in parts {
      switch kind {
      case .text: append(text, to: &runs)
      case .emoji(let shortcode, let url): runs.append(.emoji(shortcode: shortcode, url: url))
      case .url(let link): runs.append(.link(label: linkLabel(link.url), url: link.url))
      case .hashtag: runs.append(.hashtag(text))
      case .reference(let reference): runs.append(run(of: reference, as: text))
      }
    }
    return runs
  }

  private static func run(of reference: NostrReference, as text: String) -> HomeTextRun {
    switch reference.entity {
    case .npub(let key): return .mention(key)
    case .nprofile(let pointer): return .mention(pointer.pubkey)
    case .note, .nevent, .naddr:
      guard let post = reference.entity.post else {
        return .link(label: shortened(text), url: WebViewer.njump.address(of: text))
      }
      // The entity's own relays, and those the event's tags add.
      return .note(
        post, hints: NoteHints(explicit: reference.relays, author: reference.entity.postHints.author))
    }
  }

  private static func append(_ text: String, to runs: inout [HomeTextRun]) {
    if case .text(let before)? = runs.last {
      runs[runs.count - 1] = .text(before + text)
    } else {
      runs.append(.text(text))
    }
  }

  /// `nostr:naddr1…` as its first and last characters, without the scheme.
  private static func shortened(_ uri: String) -> String {
    let code = uri.drop { $0 != ":" }.drop { $0 == ":" }
    return code.count > 20 ? "\(code.prefix(12))…\(code.suffix(4))" : String(code)
  }

  /// A link's characters in a text, at most; a longer one ends in an ellipsis.
  static let linkLabelLength = 32

  /// A web link as a text shows it: its host without `www.`, then its path, cut with an ellipsis. Never the user name
  /// an address can carry before its host (`https://bank.example@evil.example` opens `evil.example`), and of a host too
  /// long to show its end, which says whose it is.
  static func linkLabel(_ url: String) -> String {
    let address = url.drop { $0 != "/" }.dropFirst(2)
    let authority = address.prefix { !"/?#".contains($0) }
    var host = authority.lastIndex(of: "@").map { authority[authority.index(after: $0)...] } ?? authority
    if host.lowercased().hasPrefix("www."), host.count > 4 { host = host.dropFirst(4) }
    guard host.count <= linkLabelLength else { return "…\(host.suffix(linkLabelLength - 1))" }
    var path = address[authority.endIndex...]
    if path == "/" { path = "" }
    let room = linkLabelLength - host.count
    return path.count <= room ? "\(host)\(path)" : "\(host)\(path.prefix(max(room - 1, 1)))…"
  }
}

extension HomePost {
  /// People a text names whose profiles are looked up, at most: a note can name hundreds, and each is a lookup.
  /// Further ones keep their short key until something else stores their profile.
  public static let maximumMentions = 20

  static func mentions(in runs: [HomeTextRun]) -> [PublicKey] {
    var mentions: [PublicKey] = []
    for case .mention(let key) in runs where !mentions.contains(key) {
      mentions.append(key)
      if mentions.count == maximumMentions { break }
    }
    return mentions
  }
}

extension HomeProfile {
  /// Characters of a name inside a text, at most: a name of many lines would push the text it stands in off the row.
  static let mentionLength = 30

  /// The name as a text shows it after an `@`: on one line, cut with an ellipsis; empty without a name.
  var mentionName: String { Self.mentionName(name ?? "") }

  static func mentionName(_ name: String) -> String {
    let line = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return line.count > mentionLength ? "\(line.prefix(mentionLength - 1))…" : line
  }
}
