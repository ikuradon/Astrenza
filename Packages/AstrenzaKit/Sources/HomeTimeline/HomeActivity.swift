import NostrKit
import ResolverCore
import ZapCore

/// What somebody did with a post of the account, in a row of its own (docs/spec.md, "Mentions"): the row's card shows
/// the post. A zap may be for the person instead, and then has no card.
public enum HomeActivity: Hashable, Sendable {
  case repost
  /// `content` is what the row draws: `heart`, one emoji, or a custom emoji's `:shortcode:` with its picture's URL.
  case reaction(content: String, emojiURL: String?)
  /// `comment` is one line; nil without one. Whether the receipt counts is not checked here: whoever feeds the rows
  /// does (`MentionsFeed`).
  case zap(satoshis: Int64, comment: String?)

  /// A like without an emoji (NIP-25).
  public static let heart = ReactionEmoji.heart.content

  var isZap: Bool { if case .zap = self { true } else { false } }

  /// What somebody reacted with.
  public var emoji: ReactionEmoji? {
    guard case .reaction(let content, let picture) = self else { return nil }
    if let picture, let custom = CustomEmoji(tag: ["emoji", String(content.dropFirst().dropLast()), picture]) {
      return ReactionEmoji(custom)
    }
    return ReactionEmoji(content) ?? .heart
  }

  /// `nil` for any other event, for a dislike ("-"), and for a receipt that is none.
  public init?(event: Event) {
    switch event.kind {
    case 6: self = .repost
    case 7:
      guard let emoji = ReactionEmoji(reaction: event) else { return nil }
      self = .reaction(content: emoji.content, emojiURL: emoji.custom?.imageURL)
    case ZapReceipt.kind:
      guard let zap = ZapReceipt(event) else { return nil }
      self = .zap(satoshis: zap.satoshis, comment: ShownText.line(zap.comment, limit: 300))
    default: return nil
    }
  }

  /// The post a reaction, a repost or a zap names, with the author its tags give it: an unchecked claim. A reaction's last `e`
  /// tag names the post (NIP-25), since some clients put the start of its conversation before it, and its last `p` tag
  /// the author.
  public static func target(of event: Event) -> (id: EventID, author: PublicKey?)? {
    if event.kind == 7 {
      let ids = event.tags.reversed().lazy.filter { $0.name == "e" }.compactMap { $0.value.flatMap(EventID.init(hex:)) }
      let people = event.tags.reversed().lazy.filter { $0.name == "p" }
        .compactMap { $0.value.flatMap(PublicKey.init(hex:)) }
      return ids.first.map { ($0, people.first) }
    }
    if event.kind == ZapReceipt.kind {
      let author = event.tags(named: "p").first?.value.flatMap(PublicKey.init(hex:))
      return event.tags(named: "e").first?.value.flatMap(EventID.init(hex:)).map { ($0, author) }
    }
    guard event.kind == 6, let repost = Repost(event: event) else { return nil }
    return repost.target.map { ($0.id, repost.targetAuthor) }
  }
}

extension HomePost {
  /// The row of `event`; with `showsActivity` a reaction (kind 7), a repost (kind 6) or a zap (kind 9735) is one about
  /// the account's post (`Body.activity`), and without it as Home draws it. With it no relay the event names is a hint for the note in its
  /// card or the one it answers: anybody can write to the account, and would choose where the app connects.
  public init?(event: Event, showsActivity: Bool) {
    guard showsActivity, [6, 7, ZapReceipt.kind].contains(event.kind) else {
      self.init(event: event)
      if showsActivity { answered = answered?.withoutNamedRelays }
      if showsActivity, let card {
        let hints = NoteHints(author: card.hints.author, referencing: card.hints.referencing)
        self.card = HomeCardNote(name: card.name, hints: hints, state: card.state)
      }
      return
    }
    guard let activity = HomeActivity(event: event) else { return nil }
    let card = HomeActivity.target(of: event).map {
      HomeCardNote(id: $0.id, hints: NoteHints(author: $0.author, referencing: [event.id]))
    }
    // A receipt is signed by a server; who zapped is in the request it holds.
    let person = event.kind == ZapReceipt.kind ? ZapReceipt(event)?.sender : event.pubkey
    guard let person, card != nil || event.kind == ZapReceipt.kind else { return nil }
    self.init(
      id: event.id, author: person, createdAt: event.createdAt, text: "", body: .activity(activity), card: card)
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

  /// The row's jobs: who did it, the emoji, and the account's post, or what its card still needs.
  func activityJobs(
    _ wanted: (String, ImageUse) -> ResolveJob?, loadable: (String) -> Bool
  ) -> [ResolveJob] {
    var jobs: [ResolveJob] = []
    let emoji = signs.compactMap(\.activity?.emoji?.custom).compactMap { wanted($0.imageURL, $0.use) }
    for job in people.flatMap({ $0.profileJobs(wanted, address: false) }) + emoji + cardJobs(wanted, loadable: loadable)
    where !jobs.contains(job) { jobs.append(job) }
    return jobs
  }

  /// The pictures one tap loads in mobile data mode: everybody's the row draws, and the emoji.
  func waitingInCrowd(ready: (String, ImageUse) -> Bool, loadable: (String) -> Bool) -> [ResolveJob] {
    var jobs: [ResolveJob] = []
    let emoji = signs.compactMap(\.activity?.emoji?.custom).filter {
      loadable($0.imageURL) && !ready($0.imageURL, $0.use)
    }
    let faces = people.flatMap { $0.profile?.waitingForTap(ready: ready, loadable: loadable) ?? [] }
    for job in faces + emoji.map({ .image($0.imageURL, $0.use) }) where !jobs.contains(job) { jobs.append(job) }
    return jobs
  }
}
