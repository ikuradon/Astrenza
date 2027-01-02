import Dispatch
import HomeTimeline
import NostrKit
import StoreCore

/// The store reads of a profile (decision 0002, "Profiles") or a hashtag's list, off the main actor like Home's
/// (`HomeFeed`): the header's stored kind 0 and kind 3 with the author's relay list, the stored posts down to what
/// coverage proves, and the context of every batch. It keeps the authors whose stored profile it already read, so a
/// batch does not read them again.
public actor ProfileFeed {
  let store: any EventStore & Sendable
  let subject: PostListSubject
  private(set) var mutes: MuteRules
  /// What a hashtag's posts are folded by; `nil`: nothing.
  private var spam: SpamRules?
  private var knownProfiles: Set<PublicKey> = []

  static let pageLimit = 100

  public init(
    store: any EventStore & Sendable, subject: PostListSubject, mutes: MuteRules = .none, spam: SpamRules? = nil
  ) {
    self.store = store
    self.subject = subject
    self.mutes = mutes
    self.spam = spam
  }

  /// The author's stored kind 0 and kind 3 (the header) and kind 10002 (the relays the profile's queries read), and the
  /// stored kind 0 of the people the biography names. Not learned as known: only the header takes them, so the first
  /// read's context still brings the kind 0 to the lists' rows. None for a hashtag.
  public func lists() throws -> [Event] {
    dispatchPrecondition(condition: .notOnQueue(.main))
    guard case .author(let author) = subject else { return [] }
    let own = try store.events(matching: Filter(authors: [author], kinds: [0, 3, RelayLists.relayListKind]))
    return own + (try ProfileBio.named(in: own, by: author, store))
  }

  /// The stored profiles of the people the author's biography names, when `batch` brings a newer biography.
  public func named(in batch: [Event]) throws -> [Event] {
    dispatchPrecondition(condition: .notOnQueue(.main))
    guard case .author(let author) = subject, batch.contains(where: { $0.kind == 0 && $0.pubkey == author }) else {
      return []
    }
    return try ProfileBio.named(in: batch, by: author, store)
  }

  /// The next stored page of the author's notes and reposts, or of the hashtag's notes, with their context: from
  /// `since` (inclusive; `nil`: no lower bound) down from `until` (inclusive; `nil`: the newest), below the post `below`
  /// when one is given; `cut` when more may follow its last post.
  public func posts(since: Int64?, until: Int64? = nil, below: TimelineCursor? = nil) throws -> HomeStorePage {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let page = try store.timelinePage(
      matching: subject.filter(since: since, until: until), from: below, direction: .older, inclusive: false,
      limit: Self.pageLimit)
    return try self.page(of: page, cut: page.count == Self.pageLimit)
  }

  /// The stored posts around `moment` of the time a list knows, read as Home reads those around a saved post
  /// (`HomeStoreReads.window`), with their context; `cut` when more may follow the last one, `isCutAbove` when more may
  /// stand above the first. The newer ones are no more than the older ones: those after them come as the reader goes up.
  public func posts(
    around moment: Int64, within known: ClosedRange<Int64>
  ) throws -> (page: HomeStorePage, isCutAbove: Bool) {
    dispatchPrecondition(condition: .notOnQueue(.main))
    // From below every post of the second after it.
    let (above, older) = try HomeStoreReads.posts(
      around: HomeGapKeys.key(moment + 1), store,
      matching: subject.filter(since: known.lowerBound, until: known.upperBound), above: Self.pageLimit)
    return (try page(of: above + older, cut: older.count == Self.pageLimit), above.count == Self.pageLimit)
  }

  /// The next stored page above the post `above`, newest first, up to `until` (inclusive; `nil`: the newest); `cut` when
  /// more may stand above its first post.
  public func posts(above: TimelineCursor, until: Int64?) throws -> HomeStorePage {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let events = try store.timelinePage(
      matching: subject.filter(since: above.createdAt, until: until), from: above, direction: .newer,
      inclusive: false, limit: Self.pageLimit)
    return try page(of: events.reversed(), cut: events.count == Self.pageLimit)
  }

  private func page(of events: [Event], cut: Bool) throws -> HomeStorePage {
    learnProfiles(events)
    let context = try HomeStoreReads.context(for: events, in: store) { knownProfiles.contains($0) }
    learnProfiles(context)
    var page = HomeStorePage(events: events, context: context, cut: cut)
    page.muted = mutes.verdict(on: events, context: context, spam: spam)
    return page
  }

  /// The context of a batch the sync stored (`HomeStoreReads.context`).
  public func context(for batch: [Event]) throws -> [Event] {
    dispatchPrecondition(condition: .notOnQueue(.main))
    learnProfiles(batch)
    let context = try HomeStoreReads.context(for: batch, in: store) { knownProfiles.contains($0) }
    learnProfiles(context)
    return context
  }

  /// A batch with its context and the verdict on both (`HomeFeed.judged`).
  public func judged(_ batch: [Event]) throws -> HomeStorePage {
    let context = try context(for: batch)
    var page = HomeStorePage(events: batch, context: context, cut: false)
    page.muted = mutes.verdict(on: batch, context: context, spam: spam)
    return page
  }

  /// New rules, for what a list holds and for every later read (`HomeFeed.judge`).
  public func judge(_ request: HomeMuteRequest, spam rules: SpamRules? = nil) throws -> HomeMuteAnswer {
    dispatchPrecondition(condition: .notOnQueue(.main))
    mutes = request.rules
    spam = rules ?? spam
    return try HomeStoreReads.judge(request, in: store, spam: spam)
  }

  private func learnProfiles(_ events: [Event]) {
    for event in events where event.kind == 0 { knownProfiles.insert(event.pubkey) }
  }
}

extension ProfileBio {
  /// The stored profiles of the people that the newest biography of `author` among `events` names, for their names.
  static func named(in events: [Event], by author: PublicKey, _ store: any EventStore) throws -> [Event] {
    var header = ProfileHeader(author: author)
    _ = header.ingest(events)
    let people = header.bio.mentions.filter { $0 != author }
    return people.isEmpty ? [] : try store.events(matching: Filter(authors: people, kinds: [0]))
  }
}
