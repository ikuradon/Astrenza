import NostrKit

/// The tags a draft is posted with, from the same parse the timeline shows (decision 0002, "Content parser"), so what
/// is posted and how it is shown never disagree. `Compose` builds the events around them.
public enum DraftTags {
  public enum Outcome: Hashable, Sendable {
    case tags([Tag])
    case refused(Refusal)
  }

  /// Which references also get a tag. A mention or quote is found from the content alone whether or not it has one, so
  /// a `p` tag only notifies the person and a `q` tag only marks the note as quoted. Every caller says so, and neither
  /// has a default; `Compose` asks for both (docs/spec.md, "Posting").
  public struct ReferenceTags: Hashable, Sendable {
    /// `p` for every `npub` and `nprofile`.
    public var mentions: Bool
    /// `q` for every `note`, `nevent` and `naddr`.
    public var quotes: Bool

    public init(mentions: Bool, quotes: Bool) {
      self.mentions = mentions
      self.quotes = quotes
    }
  }

  public enum Refusal: Hashable, Sendable {
    /// The draft, or a tag it would be posted with (an upload's metadata, a drawn emoji), holds what looks like a
    /// private key (`nsec1` and 58 bech32 characters, with or without `nostr:`).
    case containsPrivateKey
  }

  /// The parse of a draft: the user's emoji set and the uploaded media's metadata; an upload whose URL the text no
  /// longer holds gets no box, since it is not posted.
  public static func content(
    of draft: String, emoji: [String: String], media: [MediaAttachment], limits: ContentLimits = .standard
  ) -> NoteContent {
    NoteContent(
      draft, context: ContentContext(attachments: media, emoji: emoji, boxesAttachmentsWithoutURL: false),
      limits: limits)
  }

  /// The draft's tags, or a refusal when the draft or one of its tags holds a private key.
  public static func tags(
    for draft: String, emoji: [String: String], media: [MediaAttachment], references: ReferenceTags,
    limits: ContentLimits = .standard
  ) -> Outcome {
    if containsPrivateKey(draft) { return .refused(.containsPrivateKey) }
    let tags = tags(for: content(of: draft, emoji: emoji, media: media, limits: limits), references: references)
    if tags.contains(where: { $0.fields.contains(where: containsPrivateKey) }) { return .refused(.containsPrivateKey) }
    return .tags(tags)
  }

  /// The tags of a parsed draft, each once, in this order: when `references` asks for them, `p` for every `npub` and
  /// `nprofile` (with its first relay hint) and `q` for every `note`, `nevent` and `naddr` (NIP-18: relay hint, and the
  /// author of an nevent that names one); `t` for every hashtag (lowercased, NIP-24), `emoji` for every drawn shortcode (NIP-30),
  /// `imeta` for every media URL with uploaded metadata (NIP-92). Within a kind, in the order of the text; the first
  /// part of a key decides its tag. Internal: callers go through `tags(for:emoji:media:references:limits:)`, which
  /// refuses a private key.
  static func tags(for content: NoteContent, references: ReferenceTags) -> [Tag] {
    var lists = Array(repeating: TagList(), count: Group.allCases.count)
    for part in content.parts {
      guard let entry = entry(for: part.kind) else { continue }
      if entry.group == .mention && !references.mentions || entry.group == .quote && !references.quotes { continue }
      lists[entry.group.rawValue].add(entry.key, entry.tag)
    }
    return lists.flatMap(\.tags)
  }

  /// The tag kinds, in the order they are sent.
  private enum Group: Int, CaseIterable {
    case mention, quote, hashtag, emoji, media
  }

  /// A part's tag and the key it is kept once by.
  private struct Entry {
    let group: Group
    let key: String
    let tag: Tag
  }

  /// Nil for a part that names nothing.
  private static func entry(for kind: ContentPart.Kind) -> Entry? {
    switch kind {
    case .reference(let reference):
      referenceEntry(reference)
    case .hashtag(let hashtag):
      Entry(group: .hashtag, key: hashtag.tagValue, tag: ["t", hashtag.tagValue])
    case .emoji(let shortcode, let url):
      Entry(group: .emoji, key: shortcode, tag: ["emoji", shortcode, url])
    case .url(let link):
      link.attachment.map { attachment in
        Entry(group: .media, key: link.url, tag: Tag(["imeta"] + attachment.fields.map { "\($0.key) \($0.value)" }))
      }
    case .text:
      nil
    }
  }

  /// The reference's first relay hint goes into its tag.
  private static func referenceEntry(_ reference: NostrReference) -> Entry {
    let hint = reference.relays.prefix(1)
    switch reference.entity {
    case .npub(let key):
      return Entry(group: .mention, key: key.hex, tag: Tag(["p", key.hex] + hint))
    case .nprofile(let pointer):
      return Entry(group: .mention, key: pointer.pubkey.hex, tag: Tag(["p", pointer.pubkey.hex] + hint))
    case .note(let id):
      return Entry(group: .quote, key: id.hex, tag: Tag(["q", id.hex] + hint))
    case .nevent(let pointer):
      let author = pointer.author.map { [hint.first ?? "", $0.hex] } ?? Array(hint)
      return Entry(group: .quote, key: pointer.id.hex, tag: Tag(["q", pointer.id.hex] + author))
    case .naddr(let pointer):
      let address = pointer.coordinate.description
      return Entry(group: .quote, key: address, tag: Tag(["q", address] + hint))
    }
  }

  /// `nsec1` (any case) and at least 58 bech32 characters, anywhere: checked on the characters only, never decoded,
  /// so a key is never read into memory as one. A false match only asks the user to look again.
  public static func containsPrivateKey(_ draft: String) -> Bool { privateKey(in: draft) != nil }

  /// A text the account shows as its own, such as its name, holds a private key or a piece of one: `nsec1` and at least
  /// 20 bech32 characters, as a damaged one leaves. Fewer may be a text about such keys.
  public static func containsPrivateKeyPiece(_ text: String) -> Bool { privateKey(in: text, atLeast: 20) != nil }

  /// The same for a text typed where an address belongs: any word of it that begins as a private key does. No address
  /// has one, so nothing of it needs to follow.
  public static func containsPrivateKeyPiece(inAddress text: String) -> Bool {
    text.lowercased().split { !$0.isLetter && !$0.isNumber }.contains { $0.hasPrefix("nsec1") }
      || containsPrivateKeyPiece(text)
  }

  /// The same for a text that may go to relays as it is, such as the words of a search: an encrypted key (NIP-49,
  /// `ncryptsec1`) counts too, whose password can be tried without end.
  public static func containsPrivateKeyPiece(inWords text: String) -> Bool {
    let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }
    return ["nsec1", "ncryptsec1"].contains { prefix in
      words.contains { $0.hasPrefix(prefix) } || privateKey(in: text, atLeast: 20, prefix: prefix) != nil
    }
  }

  /// The draft without what `containsPrivateKey` finds: a draft is kept in the store, where a key never goes.
  public static func withoutPrivateKeys(_ draft: String) -> String {
    var kept = draft
    while let key = privateKey(in: kept) {
      let start = kept.utf8.index(kept.startIndex, offsetBy: key.lowerBound)
      kept.removeSubrange(start..<kept.utf8.index(start, offsetBy: key.count))
    }
    return kept
  }

  /// Where the first one is, in UTF-8 bytes. `length`: the bech32 characters it has at least; a whole key has 58.
  private static func privateKey(
    in draft: String, atLeast length: Int = 58, prefix: String = "nsec1"
  ) -> Range<Int>? {
    let bytes = Array(draft.utf8)
    let prefix = Array(prefix.utf8)
    var index = 0
    while index + prefix.count + length <= bytes.count {
      if bytes[index..<index + prefix.count].map(\.asciiLowercased).elementsEqual(prefix) {
        let data = bytes[(index + prefix.count)...].prefix { bech32Bytes.contains($0.asciiLowercased) }
        if data.count >= length { return index..<data.endIndex }
      }
      index += 1
    }
    return nil
  }

  private static let bech32Bytes = Set("qpzry9x8gf2tvdw0s3jn54khce6mua7l".utf8)

  /// Tags kept once per key (compared by UTF-8 bytes), in the order added.
  private struct TagList {
    var keys = Set<[UInt8]>()
    var tags: [Tag] = []

    mutating func add(_ key: String, _ tag: Tag) {
      if keys.insert(Array(key.utf8)).inserted { tags.append(tag) }
    }
  }
}
