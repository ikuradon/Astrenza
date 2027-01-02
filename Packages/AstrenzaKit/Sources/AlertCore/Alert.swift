import HomeTimeline
import NostrKit
import ZapCore

/// One thing an account is told of.
public struct Alert: Hashable, Sendable {
  public let account: PublicKey
  public let kind: AlertKind
  public let event: EventID
  /// Who did it, and what they are called. Without a name nobody knows who it was: a push server tells of some things
  /// that way.
  public let person: PublicKey
  public let name: String
  /// What a tap opens; nil: the tab, for a zap to the person.
  public let post: EventID?
  /// What it says, or the account's post it is about. Nil when there are no words, as under a picture.
  public let text: AlertText?
  public let at: Int64
  /// What it is when its tags are wrong about whose post it answers or quotes, which anybody can write: that post is not
  /// stored. Nil when what is known says it.
  public var otherwise: AlertKind?
  /// What somebody reacted with.
  public var emoji: ReactionEmoji?
  /// What a zap brought, and whether it was for a post of the account.
  public var satoshis: Int64 = 0
  public var isForOwnPost = false

  public init(
    account: PublicKey, kind: AlertKind, event: EventID, person: PublicKey, name: String, post: EventID?,
    text: AlertText?, at: Int64
  ) {
    self.account = account
    self.kind = kind
    self.event = event
    self.person = person
    self.name = name
    self.post = post
    self.text = text
    self.at = at
  }

  /// A direct message came. Nothing of it goes any further: who wrote it, when and what is encrypted wherever it is kept
  /// (docs/spec.md, "Direct messages"). `wrap`: the event it came in, as the relays have it.
  public init(messageIn wrap: EventID, to account: PublicKey, seenAt now: Int64) {
    self.init(account: account, kind: .message, event: wrap, person: account, name: "", post: nil, text: nil, at: now)
  }
}

/// Reads what the events that name an account are to it, by what the store holds: whose a post is only a stored post
/// says, and until it is stored the tags do, as in Mentions (`Alert.otherwise`).
public struct AlertReader: Sendable {
  private let account: PublicKey
  private let posts: [EventID: Event]
  private let articles: Set<EventCoordinate>
  private let names: [PublicKey: String]

  /// `posts`: the stored ones among `postsNamed(by:)`. `names`: of `people(in:)`, as far as they are known.
  public init(account: PublicKey, posts: [Event], names: [PublicKey: String]) {
    self.account = account
    self.posts = Dictionary(posts.map { ($0.id, $0) }) { first, _ in first }
    articles = Set(posts.compactMap(\.articleAddress))
    self.names = names.compactMapValues(Self.shown)
  }

  public static func postsNamed(by events: [Event]) -> Set<PostName> {
    Set(
      events.flatMap { event -> [PostName] in
        guard event.kind == 1 else { return [HomeActivity.target(of: event)?.id].compactMap { $0.map(PostName.id) } }
        return [event.replyReferences?.parent.id].compactMap { $0.map(PostName.id) } + event.quotes.compactMap(\.post)
      })
  }

  /// Who did it, and whom the texts name or have the picture of.
  public static func people(in events: [Event]) -> Set<PublicKey> {
    Set(
      events.flatMap { event in
        let post = HomePost(event: event)
        let pictures = post?.emoji.keys.compactMap(CustomEmoji.person(named:)) ?? []
        return [author(of: event)] + (post?.mentions ?? []) + pictures
      })
  }

  public func alert(for event: Event) -> Alert? {
    guard let kind = kind(of: event, trustingTags: true), var alert = alert(for: event, as: kind) else { return nil }
    let known = self.kind(of: event, trustingTags: false)
    alert.otherwise = known == kind ? nil : known
    return alert
  }

  /// A new post of somebody the account chose, whatever else it is to the account.
  public func alert(forPost event: Event) -> Alert? { event.kind == 1 ? alert(for: event, as: .post) : nil }

  private func alert(for event: Event, as kind: AlertKind) -> Alert? {
    let person = Self.author(of: event)
    let target = event.kind == 1 ? event.id : HomeActivity.target(of: event)?.id
    let shown = event.kind == 1 ? event : target.flatMap { posts[$0] }
    let zap = ZapReceipt(event)
    var alert = Alert(
      account: account, kind: kind, event: event.id, person: person, name: name(of: person), post: target,
      text: AlertText(zap?.comment ?? "") ?? shown.flatMap { AlertText($0, name: name) }, at: event.createdAt)
    alert.emoji = ReactionEmoji(reaction: event)
    alert.satoshis = zap?.satoshis ?? 0
    alert.isForOwnPost = shown?.pubkey == account
    return alert
  }

  private func kind(of event: Event, trustingTags: Bool) -> AlertKind? {
    func isOwn(_ post: EventID, by claimed: PublicKey?) -> Bool {
      (posts[post]?.pubkey ?? (trustingTags ? claimed : nil)) == account
    }
    switch event.kind {
    case 1:
      if let parent = event.replyReferences?.parent, isOwn(parent.id, by: parent.author) { return .reply }
      let quotesOwn = event.quotes.contains { quote in
        switch quote {
        case .event(let id, _, let author): isOwn(id, by: author)
        case .address(let address, _):
          // It names the account, but not every address is one of an article.
          PostName(address) != nil && address.pubkey == account && (trustingTags || articles.contains(address))
        }
      }
      return quotesOwn ? .quote : .mention
    case 6: return .repost
    case 7: return .reaction
    case ZapReceipt.kind: return .zap
    default: return nil
    }
  }

  private func name(of person: PublicKey) -> String { names[person] ?? Self.shortKey(of: person) }

  /// What stands for the name of somebody nobody knows the name of.
  public static func shortKey(of person: PublicKey) -> String { AlertText.short(.npub(person)) }

  /// A name as a notification shows it.
  public static func shown(_ name: String) -> String? { ShownText.line(name, limit: 50) }

  /// A receipt is signed by a server; who zapped is in the request it holds.
  private static func author(of event: Event) -> PublicKey { ZapReceipt(event)?.sender ?? event.pubkey }
}
