import NostrKit

/// The tags a draft is posted with, from the same parse the timeline shows (decision 0002, "Content parser"), so what
/// is posted and how it is shown never disagree. No signing and no posting: this only builds tags.
public enum DraftTags {
  public enum Outcome: Hashable, Sendable {
    case tags([Tag])
    case refused(Refusal)
  }

  public enum Refusal: Hashable, Sendable {
    /// The draft holds what looks like a private key (`nsec1` and 58 bech32 characters, with or without `nostr:`).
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

  /// The draft's tags, or a refusal when it holds a private key.
  public static func tags(
    for draft: String, emoji: [String: String], media: [MediaAttachment], limits: ContentLimits = .standard
  ) -> Outcome {
    if containsPrivateKey(draft) { return .refused(.containsPrivateKey) }
    return .tags(tags(for: content(of: draft, emoji: emoji, media: media, limits: limits)))
  }

  /// The tags of a parsed draft, each once, in this order: `p` for every `npub` and `nprofile` (with the nprofile's
  /// first relay as the hint), `q` for every `note`, `nevent` and `naddr` (NIP-18: relay hint, and the author of an
  /// nevent that names one), `t` for every hashtag (lowercased, NIP-24), `emoji` for every drawn shortcode (NIP-30),
  /// `imeta` for every media URL with uploaded metadata (NIP-92). Within a kind, in the order of the text; the first
  /// part of a key decides its tag.
  public static func tags(for content: NoteContent) -> [Tag] {
    var lists = Array(repeating: TagList(), count: Group.allCases.count)
    for part in content.parts {
      guard let entry = entry(for: part.kind) else { continue }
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
      referenceEntry(reference.entity)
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

  private static func referenceEntry(_ entity: NIP19Entity) -> Entry {
    switch entity {
    case .npub(let key):
      return Entry(group: .mention, key: key.hex, tag: ["p", key.hex])
    case .nprofile(let pointer):
      return Entry(
        group: .mention, key: pointer.pubkey.hex, tag: Tag(["p", pointer.pubkey.hex] + pointer.relays.prefix(1)))
    case .note(let id):
      return Entry(group: .quote, key: id.hex, tag: ["q", id.hex])
    case .nevent(let pointer):
      var fields = ["q", pointer.id.hex]
      if let author = pointer.author {
        fields += [pointer.relays.first ?? "", author.hex]
      } else if let relay = pointer.relays.first {
        fields.append(relay)
      }
      return Entry(group: .quote, key: pointer.id.hex, tag: Tag(fields))
    case .naddr(let pointer):
      let address = pointer.coordinate.description
      return Entry(group: .quote, key: address, tag: Tag(["q", address] + pointer.relays.prefix(1)))
    }
  }

  /// `nsec1` (any case) and at least 58 bech32 characters, anywhere: checked on the characters only, never decoded,
  /// so a key is never read into memory as one. A false match only asks the user to look again.
  public static func containsPrivateKey(_ draft: String) -> Bool {
    let bytes = Array(draft.utf8)
    let prefix = Array("nsec1".utf8)
    var index = 0
    while index + prefix.count + 58 <= bytes.count {
      if bytes[index..<index + prefix.count].map(\.asciiLowercased).elementsEqual(prefix) {
        let data = bytes[(index + prefix.count)...].prefix { bech32Bytes.contains($0.asciiLowercased) }
        if data.count >= 58 { return true }
      }
      index += 1
    }
    return false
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
