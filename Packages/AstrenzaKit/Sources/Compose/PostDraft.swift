import ContentParser
import Foundation
import NostrCrypto
import NostrKit
import RelayCore

/// Somebody picked for a draft: the text has them as `@name`, the post as their address. Their picture is `:@name:`.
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
/// beside it (`Pictures`), which name it by its `id`.
public struct PostDraft: Hashable, Identifiable, Sendable {
  /// Which post of its thread it is (`ThreadDraft`); empty for the one a draft begins with.
  public let id: String
  public var text: String
  /// Whom the `@names` in the text stand for. A name stays its person's for as long as there is a draft, also while the
  /// text does not have it: undoing or pasting may bring it back, and must not make it somebody else.
  public private(set) var mentions: [Mention]
  /// The custom emoji picked for it: what a `:shortcode:` in the text stands for, and somebody's picture.
  public private(set) var emoji: [CustomEmoji]
  /// The reason the post is covered for, which may be empty; `nil`: it is not covered.
  public var contentWarning: String?
  /// People it does not tell, whether its text names them or the post it answers does. Of this post alone: another one of
  /// its thread has its own. Somebody whose name is taken out and written again is still among them.
  public var notTold: Set<PublicKey>
  /// It is marked as protected (NIP-70), and goes to no relay but the account's own.
  public var isProtected: Bool

  public init(
    _ text: String = "", id: String = "", mentions: [Mention] = [], emoji: [CustomEmoji] = [],
    contentWarning: String? = nil, notTold: Set<PublicKey> = [], isProtected: Bool = false
  ) {
    self.id = id
    self.text = text
    self.mentions = mentions
    self.emoji = emoji
    self.contentWarning = contentWarning
    self.notTold = notTold
    self.isProtected = isProtected
  }

  /// There is nothing to keep. A choice who may see the post, or hears of it, is something: its text may still come, or
  /// be pictures, which are kept elsewhere.
  public var isEmpty: Bool { text.isEmpty && contentWarning == nil && notTold.isEmpty && !isProtected }

  /// Blank space alone is nothing written.
  public var isBlank: Bool { text.allSatisfy(\.isWhitespace) }

  /// An empty one to go on with after this one: as covered and as protected as it, and with its people and emoji.
  func following() -> PostDraft {
    PostDraft(
      id: UUID().uuidString, mentions: mentions, emoji: emoji, contentWarning: contentWarning, isProtected: isProtected)
  }

  /// A text that is cut out of one post of a thread and put into another keeps what it stands for.
  mutating func share(_ other: PostDraft) { (mentions, emoji) = (other.mentions, other.emoji) }

  // MARK: Emoji

  /// What to write for `custom`, which it stands for from now on. One that is called as another one gets a number: a
  /// post has one picture for each shortcode.
  public mutating func shortcode(for custom: CustomEmoji) -> String {
    if let known = emoji.first(where: { $0.imageURL == custom.imageURL && $0.person == nil }) { return known.shortcode }
    var named = custom
    var number = 1
    while emoji.contains(where: { $0.shortcode == named.shortcode }) {
      number += 1
      named.shortcode = "\(custom.shortcode)_\(number)"
      // Its set has none of that name.
      named.setAddress = nil
    }
    emoji.append(named)
    return named.shortcode
  }

  /// What to write for somebody's picture: their name, as nobody could read 63 letters of a key in the middle of a text.
  public mutating func picture(
    _ picture: CustomEmoji, of person: PublicKey, named name: String?, shortKey: String
  ) -> String {
    if !emoji.contains(where: { $0.shortcode == picture.shortcode }) { emoji.append(picture) }
    return ":@\(mention(person, named: name, shortKey: shortKey)):"
  }

  /// Where the text has somebody's picture, with both colons.
  public var facePlaces: [Range<String.Index>] { places.filter(\.isPicture).map(\.range) }

  // MARK: People

  /// The name to write for `person`, who counts from now on wherever the text has it after an "@". Whoever has a name
  /// another one was picked with before gets a piece of the key beside it.
  public mutating func mention(_ person: PublicKey, named name: String?, shortKey: String) -> String {
    if let known = mentions.first(where: { $0.key == person }) { return known.name }
    let words = String((name ?? "").unicodeScalars.drop(while: Self.isLeftOut)).split(whereSeparator: \.isWhitespace)
    let name = words.isEmpty ? shortKey : words.joined(separator: " ")
    let names = [name, "\(name) (\(shortKey))", "\(name) (\(person.hex))"]
    let free = names.first { name in !mentions.contains { $0.name.lowercased() == name.lowercased() } }
    let mention = Mention(name: free ?? person.hex, key: person)
    mentions.append(mention)
    return mention.name
  }

  /// What a name does not begin with after its "@": another one, white space, or what would join the "@" to one character
  /// with itself, as an accent or the rest of an emoji does. The text would have no "@" any more.
  private static func isLeftOut(_ scalar: Unicode.Scalar) -> Bool {
    "@＠".unicodeScalars.contains(scalar) || scalar.properties.isWhitespace || "@\(scalar)".count == 1
  }

  /// Those the text names now, each once. A picture of somebody does not name them.
  public var mentioned: [PublicKey] {
    var seen: Set<PublicKey> = []
    return places.filter { !$0.isPicture }.map(\.key).filter { seen.insert($0).inserted }
  }

  /// The text as it is posted: an address in place of each `@name`, with a relay the person's posts are found on, and
  /// `:npub1…:` for somebody's picture.
  public func written(seenOn relays: [PublicKey: RelayURL] = [:]) -> String {
    var written = ""
    var index = text.startIndex
    for place in places {
      written += text[index..<place.range.lowerBound]
      index = place.range.upperBound
      if place.isPicture, let picture = emoji.first(where: { $0.person == place.key }) {
        // The colon would make that word the start of their address, which tells them.
        if written.suffix(5).lowercased() == "nostr" { written += " " }
        written += ":\(picture.shortcode):"
        continue
      }
      // Two addresses in a row would be read as one that is none.
      if written.unicodeScalars.last?.isASCIIWordPart == true { written += " " }
      let hint = EventDraft.hint(relays[place.key])
      let pointer = ProfilePointer(pubkey: place.key, relays: hint.isEmpty ? [] : [hint])
      written += (try? NostrURI.uri(for: .nprofile(pointer))) ?? String(text[place.range])
    }
    return written + text[index...]
  }

  /// Where the text has the name of somebody picked, the longest one that fits. Not inside a word, an address or a
  /// link, and not as the start of a longer word: "@ali" is not in "@alice". A script without spaces goes on after a
  /// name, as in "@花子さん". With a colon of its own on either side it is the picture of somebody whose picture was picked.
  var places: [Place] {
    let longestFirst = mentions.sorted { $0.name.count > $1.name.count }
    guard !longestFirst.isEmpty else { return [] }
    var places: [Place] = []
    var index = text.startIndex
    while let sign = text[index...].firstIndex(of: "@") {
      let start = text.index(after: sign)
      index = start
      let follows = places.last?.range.upperBound == sign
      guard follows || WordBeingWritten.nameMayBegin(after: text[..<sign].last) else { continue }
      for mention in longestFirst where text[start...].starts(with: mention.name) {
        let end = text.index(start, offsetBy: mention.name.count)
        guard text[end...].unicodeScalars.first?.isSpacedWordPart != true else { continue }
        let place = place(of: mention.key, sign..<end, isNext: follows)
        places.append(place)
        index = place.range.upperBound
        break
      }
    }
    return places
  }

  struct Place {
    let range: Range<String.Index>
    let key: PublicKey
    var isPicture = false
  }

  /// `isNext`: another place ends where this one begins, so the colon before it is that one's.
  private func place(of person: PublicKey, _ name: Range<String.Index>, isNext: Bool) -> Place {
    guard !isNext, text[..<name.lowerBound].last == ":", text[name.upperBound...].first == ":",
      emoji.contains(where: { $0.person == person })
    else { return Place(range: name, key: person) }
    let colons = text.index(before: name.lowerBound)..<text.index(after: name.upperBound)
    return Place(range: colons, key: person, isPicture: true)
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
    case text, id, mentions, emoji, contentWarning, notTold, isProtected
  }

  private struct KeptMention: Codable {
    let name: String
    let key: String
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    let mentions = try? values.decodeIfPresent([KeptMention].self, forKey: .mentions)
    let emoji = try? values.decodeIfPresent([[String]].self, forKey: .emoji)
    let notTold = try? values.decodeIfPresent([String].self, forKey: .notTold)
    self.init(
      try values.decode(String.self, forKey: .text),
      id: (try? values.decodeIfPresent(String.self, forKey: .id)) ?? "",
      mentions: (mentions ?? []).compactMap { kept in
        PublicKey(hex: kept.key).map { Mention(name: kept.name, key: $0) }
      },
      emoji: (emoji ?? []).compactMap { CustomEmoji(tag: Tag($0)) },
      contentWarning: try? values.decodeIfPresent(String.self, forKey: .contentWarning),
      notTold: Set((notTold ?? []).compactMap(PublicKey.init(hex:))),
      isProtected: (try? values.decodeIfPresent(Bool.self, forKey: .isProtected)) ?? false)
  }

  public func encode(to encoder: any Encoder) throws {
    var values = encoder.container(keyedBy: CodingKeys.self)
    try values.encode(text, forKey: .text)
    if !id.isEmpty { try values.encode(id, forKey: .id) }
    if !mentions.isEmpty {
      try values.encode(mentions.map { KeptMention(name: $0.name, key: $0.key.hex) }, forKey: .mentions)
    }
    if !emoji.isEmpty { try values.encode(emoji.map(\.tag.fields), forKey: .emoji) }
    try values.encodeIfPresent(contentWarning, forKey: .contentWarning)
    if !notTold.isEmpty { try values.encode(notTold.map(\.hex).sorted(), forKey: .notTold) }
    if isProtected { try values.encode(true, forKey: .isProtected) }
  }
}

extension Unicode.Scalar {
  fileprivate var isASCIIWordPart: Bool { isASCII && isWordPart }
}
