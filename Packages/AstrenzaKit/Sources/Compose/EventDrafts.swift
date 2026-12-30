import ContentParser
import NostrCrypto
import NostrKit
import RelayCore

/// Why something is not written. A person can read each of these as a sentence, and the text stays as it is.
public enum ComposeRefusal: Error, Hashable, Sendable {
  /// A text of blank space only, or nothing to delete.
  case empty
  /// The text holds an `nsec`.
  case containsPrivateKey
  /// More than the app would read of it: past `ContentLimits.standard`, later mentions and hashtags would get no tag.
  case tooLong
  /// A reply to an event that is no kind 1 note. NIP-10 leaves those to comments (NIP-22), which the app neither shows
  /// nor writes.
  case unsupportedKind(Int)
  /// A repost of an event its author marked as protected (NIP-70): a copy of it is not theirs to spread.
  case protected
  /// A repost or a quote of an event past the end its author gave it (NIP-40).
  case ended
  /// A deletion of someone else's event, which every relay would ignore.
  case notOwnEvent
  /// The account's newest profile is not one JSON object: what other apps keep in it would be lost.
  case unreadableProfile
  /// A relay list without a relay the app can write to, or without one it can read from.
  case noWriteRelay
  case noReadRelay
  /// A list of relays for messages without one that can be used.
  case noMessageRelay
}

/// The events the app writes, before they are signed. Pure: the time and the relay a post was seen on are passed in.
///
/// `seenOn` is a relay the event can be found on, the hint other apps look there with. It is public in the event: never
/// a relay only the account knows.
extension EventDraft {
  /// People of a conversation a reply tells, with its author and those its text names: a reply to a post that names
  /// hundreds does not call them all again.
  public static let peopleLimit = 50

  /// A post (kind 1). The text is posted as written, the pictures' addresses below it. `emoji`: what the shortcodes in
  /// it stand for, the first of each. `warning`: other apps cover it until the reader wants to see it, and say this,
  /// which may be empty.
  public static func note(
    _ text: String, pictures: [UploadedPicture] = [], emoji: [CustomEmoji] = [], warning: String? = nil,
    createdAt: Int64
  ) throws(ComposeRefusal) -> EventDraft {
    let content = content(text, pictures)
    return EventDraft(
      kind: 1, content: content, tags: try tags(of: content, pictures, emoji, warning), createdAt: createdAt)
  }

  /// A reply to a note (NIP-10): marked `e` tags for the start of the conversation and for `parent`, one only when
  /// they are the same note, and `p` tags for the parent's author, the people the text names and those the parent
  /// named, each once and never `account` itself.
  public static func reply(
    _ text: String, pictures: [UploadedPicture] = [], emoji: [CustomEmoji] = [], warning: String? = nil,
    to parent: Event, seenOn relay: RelayURL? = nil, by account: PublicKey, createdAt: Int64
  ) throws(ComposeRefusal) -> EventDraft {
    guard parent.kind == 1 else { throw .unsupportedKind(parent.kind) }
    let content = content(text, pictures)
    let written = try tags(of: content, pictures, emoji, warning)
    let tags =
      conversation(of: parent, seenOn: relay)
      + people(of: parent, named: written.filter { $0.name == "p" }, by: account)
      + written.filter { $0.name != "p" }
    return EventDraft(kind: 1, content: content, tags: tags, createdAt: createdAt)
  }

  /// A post with `event` as its quote card (NIP-18): the text and the pictures, then the quoted event's address on a
  /// line of its own, where other apps look for it. Its author is told.
  public static func quote(
    _ text: String, pictures: [UploadedPicture] = [], emoji: [CustomEmoji] = [], warning: String? = nil,
    of event: Event, seenOn relay: RelayURL? = nil, by account: PublicKey, createdAt: Int64
  ) throws(ComposeRefusal) -> EventDraft {
    guard !event.hasEnded(at: createdAt) else { throw .ended }
    let content = content(text, pictures)
    guard !content.allSatisfy(\.isWhitespace) else { throw .empty }
    let address = NostrURI.address(
      of: event.id, author: event.pubkey, kind: event.kind, seenOn: relay.map { [$0] } ?? [])
    let quoting = content + "\n" + address
    var draft = EventDraft(
      kind: 1, content: quoting, tags: try tags(of: quoting, pictures, emoji, warning), createdAt: createdAt)
    if event.pubkey != account, !draft.tags.contains(where: { $0.name == "p" && $0.value == event.pubkey.hex }) {
      draft.tags.insert(["p", event.pubkey.hex], at: 0)
    }
    return draft
  }

  /// A reaction (NIP-25, kind 7): a like ("+"), an emoji, or a custom one with the tag that says where its picture is
  /// (NIP-30).
  public static func reaction(
    to event: Event, with emoji: ReactionEmoji = .heart, seenOn relay: RelayURL? = nil, createdAt: Int64
  ) -> EventDraft {
    let tags = [reference(to: event, seenOn: relay), ["p", event.pubkey.hex], kindTag(event)]
    let picture = emoji.custom.map { [$0.tag] } ?? []
    return EventDraft(
      kind: 7, content: emoji.content, tags: tags + addressTags(event, seenOn: relay) + picture, createdAt: createdAt)
  }

  /// A repost (NIP-18): kind 6 of a note, kind 16 of anything else, with the event itself as the content.
  public static func repost(
    of event: Event, seenOn relay: RelayURL? = nil, createdAt: Int64
  ) throws(ComposeRefusal) -> EventDraft {
    guard !event.tags.contains(where: { $0.name == "-" }) else { throw .protected }
    guard !event.hasEnded(at: createdAt) else { throw .ended }
    var tags = [reference(to: event, seenOn: relay), ["p", event.pubkey.hex]]
    if event.kind != 1 { tags += [kindTag(event)] + addressTags(event, seenOn: relay) }
    // Written again from the signed fields: what was received may carry others, which a relay can add and nobody signed.
    let signed = Event(
      id: event.id, pubkey: event.pubkey, createdAt: event.createdAt, kind: event.kind, tags: event.tags,
      content: event.content, sig: event.sig)
    return EventDraft(
      kind: event.kind == 1 ? 6 : 16, content: signed.rawJSONString, tags: tags, createdAt: createdAt)
  }

  /// Asks the relays to delete events of `account` (NIP-09, kind 5): a post, or the reactions or reposts taken back. It
  /// names the people those events were for, since that is how it finds the relays they went to.
  public static func deletion(
    of events: [Event], by account: PublicKey, createdAt: Int64
  ) throws(ComposeRefusal) -> EventDraft {
    guard !events.isEmpty else { throw .empty }
    guard events.allSatisfy({ $0.pubkey == account }) else { throw .notOwnEvent }
    var tags = events.map { Tag(["e", $0.id.hex]) } + events.flatMap { addressTags($0, seenOn: nil) }
    for tag in events.map(kindTag) where !tags.contains(tag) { tags.append(tag) }
    var told: Set<PublicKey> = [account]
    for case let person? in events.flatMap({ $0.tags(named: "p") }).map({ $0.value.flatMap(PublicKey.init(hex:)) })
    where told.insert(person).inserted {
      tags.append(["p", person.hex])
    }
    return EventDraft(kind: 5, content: "", tags: tags, createdAt: createdAt)
  }

  // MARK: Tags

  /// The tags the text itself asks for: mentions (each tells the person), quotes, hashtags and custom emoji (each with
  /// the set it is from, as in a reaction), and what is known of the pictures in it; and the content warning (NIP-36), whose reason is always given a place, since not every app reads
  /// a tag without one.
  private static func tags(
    of text: String, _ pictures: [UploadedPicture], _ emoji: [CustomEmoji], _ warning: String?
  ) throws(ComposeRefusal) -> [Tag] {
    guard !text.allSatisfy(\.isWhitespace) else { throw .empty }
    let reason = warning?.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    if let reason, DraftTags.containsPrivateKey(reason) { throw .containsPrivateKey }
    let media = pictures.compactMap(\.attachment)
    let named = Dictionary(emoji.map { ($0.shortcode, $0) }, uniquingKeysWith: { first, _ in first })
    let addresses = named.mapValues(\.imageURL)
    switch DraftTags.tags(for: text, emoji: addresses, media: media, references: .init(mentions: true, quotes: true)) {
    case .refused(.containsPrivateKey): throw .containsPrivateKey
    case .tags(let tags):
      guard DraftTags.content(of: text, emoji: addresses, media: media).isComplete else { throw .tooLong }
      let tags = tags.map { tag in tag.name == "emoji" ? tag.value.flatMap { named[$0]?.tag } ?? tag : tag }
      return tags + (reason.map { [["content-warning", $0]] } ?? [])
    }
  }

  /// The `e` tags of a reply to `parent`. The start is what the parent names, in marked or positional tags, read as the
  /// conversation is drawn (`Event.replyReferences`); a parent that names only what it answers has that for a start.
  private static func conversation(of parent: Event, seenOn relay: RelayURL?) -> [Tag] {
    func tag(_ id: EventID, _ relay: RelayURL?, _ marker: String, _ author: PublicKey?) -> Tag {
      Tag(["e", id.hex, hint(relay), marker] + (author.map { [$0.hex] } ?? []))
    }
    guard let (named, answered) = parent.replyReferences, case let root = named ?? answered, root.id != parent.id
    else { return [tag(parent.id, relay, "root", parent.pubkey)] }
    return [
      tag(root.id, root.relay.flatMap(RelayURL.init(normalizing:)), "root", root.author),
      tag(parent.id, relay, "reply", parent.pubkey),
    ]
  }

  /// The `p` tags of a reply. Only the keys of those the parent names are taken over, never the rest of its tags.
  private static func people(of parent: Event, named: [Tag], by account: PublicKey) -> [Tag] {
    var told: Set = [account.hex]
    var tags = ([["p", parent.pubkey.hex]] + named).filter { $0.value.map { told.insert($0).inserted } ?? false }
    for tag in parent.tags where tag.name == "p" && tags.count < peopleLimit {
      guard let key = tag.value.flatMap(PublicKey.init(hex:)), told.insert(key.hex).inserted else { continue }
      tags.append(["p", key.hex])
    }
    return tags
  }

  /// `["e", <id>, <relay>, <author>]` (NIP-01).
  private static func reference(to event: Event, seenOn relay: RelayURL?) -> Tag {
    ["e", event.id.hex, hint(relay), event.pubkey.hex]
  }

  static func kindTag(_ event: Event) -> Tag { ["k", String(event.kind)] }

  /// The `a` tag that names every version of an addressable event; none for any other.
  static func addressTags(_ event: Event, seenOn relay: RelayURL?) -> [Tag] {
    guard event.kindClass == .addressable else { return [] }
    let identifier = event.tags.first { $0.name == "d" }?.value ?? ""
    let address = EventCoordinate(kind: event.kind, pubkey: event.pubkey, identifier: identifier).description
    return [relay == nil ? ["a", address] : ["a", address, hint(relay)]]
  }

  /// The relay field of a tag: empty when no relay is known. One copied from another post may be any length.
  static func hint(_ relay: RelayURL?) -> String {
    guard let relay, relay.string.utf8.count <= NostrURI.relayBytes else { return "" }
    return relay.string
  }
}
