import ContentParser
import NostrCrypto
import NostrKit
import RelayCore

/// Somebody picked for a draft: the text has them as `@name`, the post as their address.
public struct Mention: Hashable, Sendable {
  /// As the text has it after the "@".
  public let name: String
  public let key: PublicKey

  public init(name: String, key: PublicKey) {
    self.name = name
    self.key = key
  }
}

/// A post that is being written (docs/spec.md, "The composer"), as it is kept until it is out. Its pictures are files
/// beside it (`Pictures`).
public struct PostDraft: Hashable, Sendable {
  public var text: String
  /// Whom the `@names` in the text stand for. A name stays its person's for as long as there is a draft, also while the
  /// text does not have it: undoing or pasting may bring it back, and must not make it somebody else.
  public private(set) var mentions: [Mention]
  /// The reason the post is covered for, which may be empty; `nil`: it is not covered.
  public var contentWarning: String?

  public init(_ text: String = "", mentions: [Mention] = [], contentWarning: String? = nil) {
    self.text = text
    self.mentions = mentions
    self.contentWarning = contentWarning
  }

  /// There is nothing to keep.
  public var isEmpty: Bool { text.isEmpty && contentWarning == nil }

  // MARK: People

  /// The name to write for `person`, who counts from now on wherever the text has it after an "@". Whoever has a name
  /// another one was picked with before gets a piece of the key beside it.
  public mutating func mention(_ person: PublicKey, named name: String?, shortKey: String) -> String {
    if let known = mentions.first(where: { $0.key == person }) { return known.name }
    let words = (name ?? "").drop { "@＠".contains($0) || $0.isWhitespace }.split(whereSeparator: \.isWhitespace)
    let name = words.isEmpty ? shortKey : words.joined(separator: " ")
    let names = [name, "\(name) (\(shortKey))", "\(name) (\(person.hex))"]
    let free = names.first { name in !mentions.contains { $0.name.lowercased() == name.lowercased() } }
    let mention = Mention(name: free ?? person.hex, key: person)
    mentions.append(mention)
    return mention.name
  }

  /// Those the text names now, each once.
  public var mentioned: [PublicKey] {
    var seen: Set<PublicKey> = []
    return places.map(\.key).filter { seen.insert($0).inserted }
  }

  /// The text as it is posted: an address in place of each `@name`, with a relay the person's posts are found on.
  public func written(seenOn relays: [PublicKey: RelayURL] = [:]) -> String {
    var written = ""
    var index = text.startIndex
    for place in places {
      written += text[index..<place.range.lowerBound]
      // Two addresses in a row would be read as one that is none.
      if written.unicodeScalars.last?.isASCIIWordPart == true { written += " " }
      let hint = EventDraft.hint(relays[place.key])
      let pointer = ProfilePointer(pubkey: place.key, relays: hint.isEmpty ? [] : [hint])
      written += (try? NostrURI.uri(for: .nprofile(pointer))) ?? String(text[place.range])
      index = place.range.upperBound
    }
    return written + text[index...]
  }

  /// Where the text has the name of somebody picked, the longest one that fits. Not inside a word, an address or a
  /// link, and not as the start of a longer word: "@ali" is not in "@alice". A script without spaces goes on after a
  /// name, as in "@花子さん".
  private var places: [(range: Range<String.Index>, key: PublicKey)] {
    let longestFirst = mentions.sorted { $0.name.count > $1.name.count }
    guard !longestFirst.isEmpty else { return [] }
    var places: [(range: Range<String.Index>, key: PublicKey)] = []
    var index = text.startIndex
    while let sign = text[index...].firstIndex(of: "@") {
      let start = text.index(after: sign)
      index = start
      let follows = places.last?.range.upperBound == sign
      guard follows || WordBeingWritten.nameMayBegin(after: text[..<sign].last) else { continue }
      for mention in longestFirst where text[start...].starts(with: mention.name) {
        let end = text.index(start, offsetBy: mention.name.count)
        guard text[end...].unicodeScalars.first?.isSpacedWordPart != true else { continue }
        places.append((sign..<end, mention.key))
        index = end
        break
      }
    }
    return places
  }

  // MARK: Length

  /// How long the text is, for the one who writes it.
  public enum Length: Hashable, Sendable {
    /// Characters written.
    case written(Int)
    /// Characters left, or too many, when the end is near: about, since it is counted in bytes and what is added when
    /// the post goes out is not known to the letter.
    case left(Int)
    case over(Int)
  }

  /// The end is near.
  static let nearEnd = 1_500
  /// What the address of a picture or of a quoted post takes, about.
  static let addressBytes = 200

  /// `addresses`: of pictures and of a quoted post, which come after the text.
  public func length(withAddresses addresses: Int) -> Length {
    let characters = text.count
    let bytes = written().utf8.count + addresses * Self.addressBytes
    let left = ContentLimits.standard.contentBytes - bytes
    guard left < Self.nearEnd, characters > 0 else { return .written(characters) }
    // What a character took so far: one byte in English, three in Japanese.
    let size = max(1, (text.utf8.count + characters / 2) / characters)
    return left >= 0 ? .left(left / size) : .over((-left + size - 1) / size)
  }
}

/// A text alone.
extension PostDraft: ExpressibleByStringLiteral {
  public init(stringLiteral text: String) { self.init(text) }
}

/// As the store keeps it. The text comes back whatever else cannot be read: drafts from before there was more than a text
/// have nothing but it.
extension PostDraft: Codable {
  private enum CodingKeys: String, CodingKey {
    case text, mentions, contentWarning
  }

  private struct KeptMention: Codable {
    let name: String
    let key: String
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    let mentions = try? values.decodeIfPresent([KeptMention].self, forKey: .mentions)
    self.init(
      try values.decode(String.self, forKey: .text),
      mentions: (mentions ?? []).compactMap { kept in
        PublicKey(hex: kept.key).map { Mention(name: kept.name, key: $0) }
      },
      contentWarning: try? values.decodeIfPresent(String.self, forKey: .contentWarning))
  }

  public func encode(to encoder: any Encoder) throws {
    var values = encoder.container(keyedBy: CodingKeys.self)
    try values.encode(text, forKey: .text)
    if !mentions.isEmpty {
      try values.encode(mentions.map { KeptMention(name: $0.name, key: $0.key.hex) }, forKey: .mentions)
    }
    try values.encodeIfPresent(contentWarning, forKey: .contentWarning)
  }
}

extension Unicode.Scalar {
  fileprivate var isASCIIWordPart: Bool { isASCII && isWordPart }
}
