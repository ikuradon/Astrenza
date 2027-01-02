import NostrKit
import ZapCore

/// Something the user does not want to read (docs/spec.md, "Mutes"): kept on the device, or read from the account's
/// NIP-51 mute list.
public struct MuteItem: Hashable, Sendable {
  public enum Kind: String, Hashable, Sendable, Codable {
    /// A public key in hexadecimal digits.
    case person
    case word
    /// Without its "#".
    case hashtag
    /// A regular expression over the text of a post.
    case regex
    /// An event id in hexadecimal digits: that post, and what is written under it.
    case conversation
    /// An event id in hexadecimal digits, or the address of an article, which its next version has too: that post
    /// alone, which the user hid. Only ever kept on the device.
    case post
  }

  public let kind: Kind
  public let value: String
  /// The end of the mute (Unix seconds); nil: it stays until it is removed.
  public var until: Int64?
  /// The user paused it on this device: it mutes nothing until they say so, and its end comes meanwhile too.
  public var isPaused: Bool

  public init(kind: Kind, value: String, until: Int64? = nil, isPaused: Bool = false) {
    self.kind = kind
    self.value = value
    self.until = until
    self.isPaused = isPaused
  }

  public func hasEnded(at time: Int64) -> Bool { until.map { $0 <= time } ?? false }

  /// Whether both are about the same person, word or post, however long.
  public func isSame(as other: MuteItem) -> Bool { kind == other.kind && value == other.value }

  /// What mutes: the items of this device and those of the account's `list`, which is never changed. One that is paused
  /// here counts nowhere, whoever wrote it.
  public static func inForce(_ own: [MuteItem], list: [MuteItem]) -> [MuteItem] {
    let paused = own.filter(\.isPaused)
    return own.filter { !$0.isPaused } + list.filter { item in !paused.contains { $0.isSame(as: item) } }
  }
}

/// The mutes of an account at one moment, compiled into one test. It says which events are muted and never why; the
/// verdict is not stored, and the events stay in the store (decision 0005).
public struct MuteRules: Sendable {
  public static let none = MuteRules([], account: nil, at: 0, version: 0)

  /// Grows with every compiled set, so a batch that was judged by an older one can be told.
  public let version: Int
  /// The muted people, never the account itself.
  public let people: Set<PublicKey>
  /// When each of them is not muted any more by itself; `Int64.max`: never.
  public let peopleEnds: [PublicKey: Int64]
  /// The posts hidden one by one.
  public let posts: Set<PostName>
  private let account: PublicKey?
  private let conversations: Set<EventID>
  private let words: [MutedWord]
  private let hashtags: [[Unicode.Scalar]]
  private let patterns: [MutePattern]

  /// `time`: items that ended by then are left out, and so are those paused.
  public init(_ items: [MuteItem], account: PublicKey?, at time: Int64, version: Int) {
    self.version = version
    self.account = account
    var values: [MuteItem.Kind: [String]] = [:]
    var ends: [PublicKey: Int64] = [:]
    for item in items where !item.hasEnded(at: time) && !item.isPaused {
      values[item.kind, default: []].append(item.value)
      guard item.kind == .person, let person = PublicKey(hex: item.value), person != account else { continue }
      // Here for an hour and in the account's list for good: for good.
      ends[person] = max(ends[person] ?? .min, item.until ?? .max)
    }
    (people, peopleEnds) = (Set(ends.keys), ends)
    conversations = Set((values[.conversation] ?? []).compactMap(EventID.init(hex:)))
    posts = Set((values[.post] ?? []).compactMap(PostName.init(tagValue:)))
    words = (values[.word] ?? []).compactMap(MutedWord.init)
    hashtags = (values[.hashtag] ?? []).map { MuteText($0).scalars }.filter { !$0.isEmpty }
    patterns = (values[.regex] ?? []).compactMap { try? MutePattern($0) }
  }

  public func isMuted(hashtag name: String) -> Bool { hashtags.contains(MuteText(name).scalars) }

  /// The ids of the muted ones. A repost (kind 6) counts as muted for who reposted, for the author and the post it
  /// names, never for the content it carries: whoever draws it asks about the stored post as well. Events of the account
  /// itself are never muted, except a repost of something muted. A reaction (kind 7) is muted for who reacted and for the
  /// conversation of the post it names, when that is among the events, never for its emoji. A zap (kind 9735) is muted
  /// like one, for who sent it, and for its comment. Nothing else is: a muted person's profile and deletions still
  /// count.
  public func muted(among events: [Event]) -> Set<EventID> {
    var muted: Set<EventID> = []
    var read: [Event] = []
    for event in events {
      if let repost = Repost(event: event) {
        if isMuted(repost, by: event.pubkey) { muted.insert(event.id) }
      } else if event.kind == 7, event.pubkey != account {
        if isMuted(event.pubkey, for: event, among: events) { muted.insert(event.id) }
      } else if event.isDrawnAsPost, event.pubkey != account {
        if isMutedUnread(event) { muted.insert(event.id) } else { read.append(event) }
      }
    }
    let zaps = events.filter { $0.kind == ZapReceipt.kind }.compactMap(Self.words(ofZap:))
    muted.formUnion(zaps.filter { isMuted($0.pubkey, for: $0, among: events) }.map(\.id))
    read += zaps.filter { !muted.contains($0.id) }
    if !words.isEmpty || !hashtags.isEmpty { muted.formUnion(read.filter(mentionsMuted).map(\.id)) }
    for pattern in patterns { muted.formUnion(Self.found(pattern, in: read)) }
    return muted
  }

  /// The muted ones among what Mentions lists: as `muted(among:)`, and a repost for the conversation of the account's
  /// post as well, like a reaction. Home shows such a repost: there it stands for the post, which is never muted.
  public func muted(amongMentions events: [Event]) -> Set<EventID> {
    muted(among: events).union(
      events.lazy.filter { $0.kind == 6 && isAboutMutedConversation($0, among: events) }.map(\.id))
  }

  /// What a zap says, as an event of who sent it: its words are theirs, inside the receipt a server wrote. The tags stay:
  /// they name the post.
  private static func words(ofZap receipt: Event) -> Event? {
    ZapReceipt(receipt).map {
      Event(
        id: receipt.id, pubkey: $0.sender, createdAt: receipt.createdAt, kind: receipt.kind, tags: receipt.tags,
        content: $0.comment, sig: receipt.sig)
    }
  }

  private func isMuted(_ person: PublicKey, for activity: Event, among events: [Event]) -> Bool {
    people.contains(person) || isAboutMutedConversation(activity, among: events)
  }

  private func isAboutMutedConversation(_ activity: Event, among events: [Event]) -> Bool {
    guard !conversations.isEmpty, let target = HomeActivity.target(of: activity)?.id else { return false }
    return conversations.contains(target)
      || events.first { $0.id == target }.map(isInMutedConversation) == true
  }

  private func isInMutedConversation(_ event: Event) -> Bool {
    if conversations.contains(event.id) { return true }
    guard let answered = event.replyReferences else { return false }
    return conversations.contains(answered.parent.id) || (answered.root?.id).map(conversations.contains) == true
  }

  private func isMuted(_ repost: Repost, by reposter: PublicKey) -> Bool {
    people.contains(reposter) || repost.targetAuthor.map(people.contains) == true
      || (repost.target?.id).map(conversations.contains) == true || repost.post.map(posts.contains) == true
  }

  /// Muted for its author or its conversation, or hidden: what answers a hidden post stays.
  private func isMutedUnread(_ event: Event) -> Bool {
    people.contains(event.pubkey) || posts.contains(event.lastingName)
      || (!conversations.isEmpty && isInMutedConversation(event))
  }

  private func mentionsMuted(_ event: Event) -> Bool {
    let text = MuteText(event.postText)
    if words.contains(where: { $0.isIn(text) }) || hashtags.contains(where: text.has(hashtag:)) { return true }
    guard !hashtags.isEmpty else { return false }
    return event.tags(named: "t").prefix(Self.maximumTags).contains { tag in
      guard let name = tag.value, name.utf8.count <= Self.maximumTagLength else { return false }
      return hashtags.contains(MuteText(name).scalars)
    }
  }

  /// The posts the pattern is in. One that takes too long to search is not muted, and after some of them the pattern is
  /// given up for the rest, so that nobody can write posts that stop the app over and over in one read.
  private static func found(_ pattern: MutePattern, in events: [Event]) -> [EventID] {
    var found: [EventID] = []
    var stopped = 0
    for event in events where stopped < maximumStopped {
      switch pattern.search(event.postText) {
      case .found: found.append(event.id)
      case .notFound: continue
      case .stopped: stopped += 1
      }
    }
    return found
  }

  private static let maximumStopped = 3
  /// Hashtags looked at in a post's tags, and their length in bytes: far more than anybody writes.
  private static let maximumTags = 500
  private static let maximumTagLength = 512
}
