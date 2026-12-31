import AlertCore
import Dispatch
import HomeTimeline
import NostrKit
import StoreCore

/// What a look for news asks the store (docs/spec.md, "Notifications").
public struct NewsQuestion: Sendable {
  public var book: AlertBook
  /// The newest entry the tab showed.
  public var seen: TimelineCursor?
  public var now: Int64
  /// Nil when it is not known: then nobody is followed.
  public var follows: Set<PublicKey>?
  /// What a list of anybody's posts folds. Mentions shows it, and no notification tells of it.
  public var spam: SpamRules?

  public init(
    book: AlertBook, seen: TimelineCursor?, now: Int64, follows: Set<PublicKey>? = nil, spam: SpamRules? = nil
  ) {
    self.book = book
    self.seen = seen
    self.now = now
    self.follows = follows
    self.spam = spam
  }
}

extension MentionsFeed {
  /// Entries looked at for news, the newest.
  static let newsLimit = 500

  /// Those of the new entries (`newEntries`) that are to be told of now: what the account chose, and nothing twice.
  public func news(_ question: NewsQuestion) throws -> [Alert] {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let (book, now) = (question.book, question.now)
    guard book.choices.isOn else { return [] }
    let begin = book.newsBegins(at: now)
    // With those told before: a text is repeated also when it comes one look later.
    let new = try newEntries(after: question.seen ?? .above(second: begin), now: now, cap: Self.newsLimit)
    let folded = question.spam?.folded(among: new) ?? []
    let news = new.filter { event in
      event.createdAt > begin && !event.hasEnded(at: now) && !book.isAnnounced(event.id) && !folded.contains(event.id)
    }
    guard !news.isEmpty else { return [] }
    let named = AlertReader.postsNamed(by: news)
    let posts = named.isEmpty ? [] : try store.events(matching: Filter(ids: named.sorted()))
    let reader = AlertReader(account: account, posts: posts, names: try names(in: news + posts))
    return news.compactMap(reader.alert).filter { alert in
      book.choices.kinds.contains(alert.kind)
        && (book.choices.from == .everyone || question.follows?.contains(alert.person) == true)
    }
  }

  private func names(in events: [Event]) throws -> [PublicKey: String] {
    let profiles = try store.events(matching: Filter(authors: AlertReader.people(in: events).sorted(), kinds: [0]))
    let names = profiles.compactMap { event in
      ProfileMetadata(event: event)?.shownName.map { (event.pubkey, $0) }
    }
    return Dictionary(names) { first, _ in first }
  }
}
