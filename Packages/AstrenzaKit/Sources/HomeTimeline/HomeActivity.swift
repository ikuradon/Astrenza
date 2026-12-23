import NostrKit
import ResolverCore

/// What somebody did with a post of the account, in a row of its own (docs/spec.md, "Mentions"): the row's card shows
/// the post.
public enum HomeActivity: Hashable, Sendable {
  case repost
  /// `content` is what the row draws: `heart`, one emoji, or a custom emoji's `:shortcode:` with its picture's URL.
  case reaction(content: String, emojiURL: String?)

  /// A like without an emoji (NIP-25).
  public static let heart = "+"
  /// Bytes a reaction draws at most: one emoji with its modifiers, or a shortcode. Its text is untrusted.
  static let maximumBytes = 64

  /// `nil` for any other event, and for a dislike ("-").
  public init?(event: Event) {
    switch event.kind {
    case 6: self = .repost
    case 7 where event.content != "-": self = Self.reaction(event)
    default: return nil
    }
  }

  private static func reaction(_ event: Event) -> HomeActivity {
    let content = event.content
    guard content.utf8.count <= maximumBytes else { return .reaction(content: heart, emojiURL: nil) }
    if content.count > 2, content.hasPrefix(":"), content.hasSuffix(":"),
      let emoji = event.customEmojiByShortcode[String(content.dropFirst().dropLast())]
    {
      return .reaction(content: content, emojiURL: emoji.imageURL)
    }
    // Words are a like as well: only an emoji shows as itself.
    guard let first = content.first, first.isEmoji else { return .reaction(content: heart, emojiURL: nil) }
    return .reaction(content: String(first), emojiURL: nil)
  }

  /// The post a reaction or a repost names, with the author its tags give it: an unchecked claim. A reaction's last `e`
  /// tag names the post (NIP-25), since some clients put the start of its conversation before it, and its last `p` tag
  /// the author.
  public static func target(of event: Event) -> (id: EventID, author: PublicKey?)? {
    if event.kind == 7 {
      let ids = event.tags.reversed().lazy.filter { $0.name == "e" }.compactMap { $0.value.flatMap(EventID.init(hex:)) }
      let people = event.tags.reversed().lazy.filter { $0.name == "p" }
        .compactMap { $0.value.flatMap(PublicKey.init(hex:)) }
      return ids.first.map { ($0, people.first) }
    }
    guard event.kind == 6, let repost = Repost(event: event) else { return nil }
    return repost.target.map { ($0.id, repost.targetAuthor) }
  }
}

extension Character {
  /// Digits and signs that can start a keycap count as emoji in Unicode, and are not meant as one here.
  fileprivate var isEmoji: Bool {
    guard let scalar = unicodeScalars.first else { return false }
    return scalar.properties.isEmojiPresentation || (scalar.properties.isEmoji && scalar.value > 0xFF)
  }
}

extension HomePost {
  /// The row of `event`; with `showsActivity` a reaction (kind 7) or a repost (kind 6) is one about the account's post
  /// (`Body.activity`), and without it as Home draws it. With it no relay the event names is a hint for the note in its
  /// card: anybody can write to the account, and would choose where the app connects.
  public init?(event: Event, showsActivity: Bool) {
    guard showsActivity, event.kind == 6 || event.kind == 7 else {
      self.init(event: event)
      if showsActivity, let card {
        let hints = NoteHints(author: card.hints.author, referencing: card.hints.referencing)
        self.card = HomeCardNote(id: card.id, hints: hints, state: card.state)
      }
      return
    }
    guard let activity = HomeActivity(event: event), let target = HomeActivity.target(of: event) else { return nil }
    self.init(
      id: event.id, author: event.pubkey, createdAt: event.createdAt, text: "", body: .activity(activity),
      card: HomeCardNote(id: target.id, hints: NoteHints(author: target.author, referencing: [event.id])))
  }

  /// What the row says somebody did, when it is such a row.
  public var activity: HomeActivity? {
    if case .activity(let activity) = body { return activity }
    return nil
  }

  /// The picture of a custom emoji somebody reacted with.
  var activityEmojiURL: String? {
    if case .reaction(_, let url) = activity { return url }
    return nil
  }

  /// The row's jobs: who did it, the emoji, and the account's post, or what its text in the card still needs.
  func activityJobs(_ wanted: (String, ImageUse) -> ResolveJob?) -> [ResolveJob] {
    var jobs = profileJobs(wanted, badge: false)
    if let url = activityEmojiURL, let job = wanted(url, .emoji) { jobs.append(job) }
    guard let card, card.state != .muted else { return jobs }
    guard card.note != nil else { return jobs + [.note(card.id)] }
    guard let post = card.post, !post.isCovered(revealed: false) else { return jobs }
    return jobs + post.textJobs(wanted).filter { !jobs.contains($0) }
  }
}
