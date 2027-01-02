import AlertCore
import Dispatch
import HomeTimeline
import NostrKit
import RelayCore
import StoreCore
import ZapCore

/// What a look for news asks the store (docs/spec.md, "Notifications").
public struct NewsQuestion: Sendable {
  public var book: AlertBook
  /// How far the tab showed them.
  public var seen: MentionsSeen?
  public var now: Int64
  /// Nil when it is not known: then nobody is followed.
  public var follows: Set<PublicKey>?
  /// What a list of anybody's posts folds. Mentions shows it, and no notification tells of it.
  public var spam: SpamRules?
  public var petnames: Petnames

  public init(
    book: AlertBook, seen: MentionsSeen?, now: Int64, follows: Set<PublicKey>? = nil, spam: SpamRules? = nil,
    petnames: Petnames = .none
  ) {
    self.book = book
    self.seen = seen
    self.now = now
    self.follows = follows
    self.spam = spam
    self.petnames = petnames
  }
}

extension MentionsFeed {
  /// Entries looked at for news, the newest. Replies, mentions and quotes are one kind of event, so those the user did
  /// not choose are among them, and an older one that was chosen must not be lost behind them.
  static let newsReach = 2_000
  /// For the names, and for what a push server could have told of.
  private static let lastLimit = 500

  /// What is to be told of now: what the account chose, and nothing twice. A post by one of the chosen people that names
  /// the account is told of as what it is to the account.
  public func news(_ question: NewsQuestion) throws -> [Alert] {
    guard question.book.choices.isOn else { return [] }
    let named = try newsOfMentions(question)
    let told = Set(named.map(\.event))
    return try named + newPosts(question).filter { !told.contains($0.event) }
  }

  /// Those of the new entries (`newEntries`) that are news.
  private func newsOfMentions(_ question: NewsQuestion) throws -> [Alert] {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let (book, now) = (question.book, question.now)
    let begin = book.newsBegins(at: now)
    // With those told before: a text is repeated also when it comes one look later.
    let new = try newEntries(
      after: question.seen ?? .above(second: begin), now: now, cap: Self.newsReach, of: book.choices.eventKinds)
    let folded = question.spam?.folded(among: new) ?? []
    let news = new.filter { event in
      event.createdAt > begin && !event.hasEnded(at: now) && !book.isAnnounced(event.id) && !folded.contains(event.id)
    }
    guard !news.isEmpty else { return [] }
    let posts = try store.posts(named: AlertReader.postsNamed(by: news))
    let reader = AlertReader(account: account, posts: posts, names: try names(in: news + posts, question.petnames))
    return news.compactMap(reader.alert(for:)).filter { book.choices.wants($0, follows: question.follows) }
  }

  /// Where the last `limit` things the account is told of were seen, the newest first: what a push server could have told
  /// of, had it watched some of these relays. No zaps, whose receipts nobody checks for this, and nothing of others'
  /// posts.
  public func relaysOfLast(
    _ limit: Int, for choices: AlertChoices, follows: Set<PublicKey>?, now: Int64
  ) throws -> [Set<RelayURL>] {
    let last = try newEntries(after: .above(second: 0), now: now, cap: Self.lastLimit, of: choices.eventKinds)
    let posts = try store.posts(named: AlertReader.postsNamed(by: last))
    let reader = AlertReader(account: account, posts: posts, names: [:])
    return try last.compactMap(reader.alert(for:)).filter { choices.wants($0, follows: follows) }
      .prefix(limit).map { try store.relays(seen: $0.event) }
  }

  /// Posts of the chosen people, whether the account follows them or not: no answers and no reposts. What it mutes holds
  /// for them too, but nothing of theirs is folded: they were chosen.
  private func newPosts(_ question: NewsQuestion) throws -> [Alert] {
    let (book, now) = (question.book, question.now)
    let begin = book.postsBegin(at: now)
    guard !book.choices.people.isEmpty, begin < now else { return [] }
    let filter = Filter(
      authors: book.choices.people, kinds: [1], since: begin + 1, until: now, limit: Self.newsReach)
    let posts = try store.events(matching: filter).filter { post in
      post.replyReferences == nil && !post.hasEnded(at: now) && !book.isAnnounced(post.id)
    }
    guard !posts.isEmpty else { return [] }
    let context = try HomeStoreReads.context(for: posts, in: store) { _ in true }
    let muted = mutes.muted(among: posts + context)
    let news = posts.filter { !muted.contains($0.id) && !HomeStoreReads.isDeleted($0, by: context) }
    let reader = AlertReader(account: account, posts: [], names: try names(in: news, question.petnames))
    return news.compactMap(reader.alert(forPost:))
  }

  /// Whom a notification is likely to name, with what the app calls them, the likeliest first and `limit` at most: the
  /// chosen people, those of the last entries, and those followed last.
  public func peopleToName(
    chosen: [PublicKey], petnames: Petnames, limit: Int
  ) throws -> [(person: PublicKey, name: String)] {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let last = try store.timelinePage(
      matching: Filter(kinds: Self.kinds, tagValues: ["p": [account.hex]]), from: nil, direction: .older,
      inclusive: false, limit: Self.lastLimit)
    let list = try store.events(
      matching: Filter(authors: [account], kinds: [RelayLists.contactListKind], limit: 1)
    ).first
    var asked: Set<PublicKey> = [account]
    let people =
      (chosen + last.flatMap { AlertReader.people(in: [$0]).sorted() }
      + (list.map { RelayLists.follows(contactList: $0) } ?? []).reversed())
      .filter { asked.insert($0).inserted }
    var named: [(person: PublicKey, name: String)] = []
    // Not all at once: a follow list can hold thousands, and only the first with a name are wanted.
    for begin in stride(from: 0, to: people.count, by: limit) where named.count < limit {
      let some = people[begin..<min(begin + limit, people.count)]
      let names = try names(of: Array(some), petnames)
      named += some.compactMap { person in
        names[person].flatMap(AlertReader.shown).map { (person: person, name: $0) }
      }
    }
    return Array(named.prefix(limit))
  }

  private func names(in events: [Event], _ petnames: Petnames) throws -> [PublicKey: String] {
    try names(of: AlertReader.people(in: events).sorted(), petnames)
  }

  private func names(of people: [PublicKey], _ petnames: Petnames) throws -> [PublicKey: String] {
    let profiles = try store.events(matching: Filter(authors: people, kinds: [0]))
    let given = people.compactMap { person in petnames[person].map { (person, $0) } }
    let names = profiles.compactMap { event in
      ProfileMetadata(event: event)?.shownName.map { (event.pubkey, $0) }
    }
    return Dictionary(given + names) { first, _ in first }
  }
}

extension AlertChoices {
  /// Of what names the account. `follows`: nil when it is not known, and then nobody is followed. What is one thing by
  /// its tags alone is told only when what it else is was chosen too: a stranger writes them.
  fileprivate func wants(_ alert: Alert, follows: Set<PublicKey>?) -> Bool {
    kinds.contains(alert.kind) && alert.otherwise.map(kinds.contains) != false
      && (from == .everyone || follows?.contains(alert.person) == true)
  }

  /// The kinds of events that can be what was chosen, of those that name the account.
  fileprivate var eventKinds: Set<Int> {
    Set(
      kinds.compactMap { kind in
        switch kind {
        case .reply, .mention, .quote: 1
        case .repost: 6
        case .reaction: 7
        case .zap: ZapReceipt.kind
        case .message, .post: nil
        }
      })
  }
}
