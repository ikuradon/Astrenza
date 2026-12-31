import Dispatch
import HomeTimeline
import NostrKit
import RelayCore
import StoreCore
import SyncCore

/// The store reads for the list of a post's quotes (docs/spec.md, "The quotes of a post"), off the main actor like
/// Home's (`HomeFeed`).
public actor PostQuotesFeed {
  private let store: any EventStore & Sendable
  private let post: EventID
  private var mutes: MuteRules
  /// What the posts are folded by, since anybody can quote; `nil`: nothing.
  private var spam: SpamRules?

  /// Notes of a page read by either tag. The `e` tag brings the post's replies too, of which a page may have no quote.
  static let step = 200

  public init(
    store: any EventStore & Sendable, post: EventID, mutes: MuteRules = .none, spam: SpamRules? = nil
  ) {
    (self.store, self.post, self.mutes, self.spam) = (store, post, mutes, spam)
  }

  // MARK: The relays

  /// The two tags a quote names the post with. One question can ask for one of them only.
  public enum Tag: String, CaseIterable, Sendable {
    case quote = "q"
    /// How older clients do it.
    case mention = "e"
  }

  /// Where quotes of `post` are asked for: where its author reads, and where the post was seen. `until`: the second an
  /// earlier question got down to. No coverage, as for the replies.
  public static func spec(
    of post: EventID, by tag: Tag, author: PublicKey?, hints: [RelayURL] = [], until: Int64? = nil,
    isMobileData: Bool = false
  ) -> QuerySpec {
    var spec = QuerySpec(
      authors: [], kinds: [1], tags: [tag.rawValue: [post.hex]], until: until, pages: isMobileData ? 2 : 10,
      recordsCoverage: false)
    spec.recipients = author.map { [$0] } ?? []
    spec.hints = isMobileData ? [] : hints
    return spec
  }

  /// Who wrote the post, and the relays that sent it.
  public func origin() throws -> (author: PublicKey?, relays: [RelayURL]) {
    dispatchPrecondition(condition: .notOnQueue(.main))
    return (try store.event(id: post)?.pubkey, try store.relays(seen: post).sorted())
  }

  // MARK: The store

  /// The next stored quotes below `below` (`nil`: from the newest), with their context, without those their authors
  /// deleted and those a mute leaves out. `next`: more may follow below it.
  public func posts(below: TimelineCursor? = nil) throws -> SearchPosts {
    dispatchPrecondition(condition: .notOnQueue(.main))
    var next = below
    while true {
      try Task.checkCancellation()
      let read = try Self.page(of: post, in: store, below: next, limit: Self.step)
      next = read.next
      let page = try shown(read.events)
      if !page.events.isEmpty || next == nil { return SearchPosts(page: page, next: next) }
    }
  }

  private func shown(_ quotes: [Event]) throws -> HomeStorePage {
    let context = try HomeStoreReads.context(for: quotes, in: store) { _ in false }
    let verdict = mutes.verdict(on: quotes, context: context, spam: spam)
    let events = quotes.filter { !verdict.ids.contains($0.id) && !HomeStoreReads.isDeleted($0, by: context) }
    var page = HomeStorePage(events: events, context: context, cut: false)
    page.muted = verdict
    return page
  }

  /// The stored quotes of `post` below `below`, newest first, of `limit` notes with either tag. As far down as both are
  /// read: `next` is there, and `nil` when that was all.
  static func page(
    of post: EventID, in store: any EventStore, below: TimelineCursor?, limit: Int
  ) throws -> (events: [Event], next: TimelineCursor?) {
    let reads = try Tag.allCases.map { tag in
      try store.timelinePage(
        matching: Filter(kinds: [1], tagValues: [tag.rawValue: [post.hex]]), from: below, direction: .older,
        inclusive: false, limit: limit)
    }
    var next: TimelineCursor?
    for case let last? in reads.filter({ $0.count == limit }).map(\.last) {
      let end = TimelineCursor(last)
      if next.map(end.lists) ?? true { next = end }
    }
    var listed: Set<EventID> = []
    let quotes = reads.joined().filter { note in
      let isRead = next.map { !$0.lists(before: TimelineCursor(note)) } ?? true
      return isRead && note.isQuote(of: post) && listed.insert(note.id).inserted
    }
    return (quotes.sorted(by: Event.listedBefore), next)
  }

  /// A batch the store inserted that says something about what shows (`PostQuotesSource.concerns`), with its own context.
  public func judged(_ batch: [Event]) throws -> HomeStorePage {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let context = try HomeStoreReads.context(for: batch, in: store) { _ in false }
    var page = HomeStorePage(events: [], context: batch + context, cut: false)
    page.muted = mutes.verdict(on: page.context)
    return page
  }

  /// New rules, for what shows and for every later read (`HomeFeed.judge`).
  public func judge(_ request: HomeMuteRequest, spam rules: SpamRules? = nil) throws -> HomeMuteAnswer {
    dispatchPrecondition(condition: .notOnQueue(.main))
    mutes = request.rules
    spam = rules ?? spam
    return try HomeStoreReads.judge(request, in: store, spam: spam)
  }
}
