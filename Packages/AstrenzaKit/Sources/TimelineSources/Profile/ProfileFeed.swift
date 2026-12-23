import Dispatch
import HomeTimeline
import NostrKit
import StoreCore

/// A profile's store reads (decision 0002, "Profiles"), off the main actor like Home's (`HomeFeed`): the header's
/// stored kind 0 and kind 3 with the author's relay list, the author's stored posts down to what coverage proves, and
/// the context of every batch. It keeps the
/// authors whose stored profile it already read, so a batch does not read them again.
public actor ProfileFeed {
  private let store: any EventStore & Sendable
  let author: PublicKey
  private var mutes: MuteRules
  private var knownProfiles: Set<PublicKey> = []

  static let pageLimit = 100

  public init(store: any EventStore & Sendable, author: PublicKey, mutes: MuteRules = .none) {
    self.store = store
    self.author = author
    self.mutes = mutes
  }

  /// The author's stored kind 0 and kind 3 (the header) and kind 10002 (the relays the profile's queries read). Not
  /// learned as known: only the header takes them, so the first read's context still brings the kind 0 to the lists'
  /// rows.
  public func lists() throws -> [Event] {
    dispatchPrecondition(condition: .notOnQueue(.main))
    return try store.events(matching: Filter(authors: [author], kinds: [0, 3, RelayLists.relayListKind]))
  }

  /// The next stored page of the author's notes and reposts, with their context: from `since` (inclusive; `nil`: no
  /// lower bound) down from `until` (inclusive; `nil`: the newest), below the post `below` when one is given; `cut`
  /// when more may follow its last post.
  public func posts(since: Int64?, until: Int64? = nil, below: TimelineCursor? = nil) throws -> HomeStorePage {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let page = try store.timelinePage(
      matching: Filter(authors: [author], kinds: [1, 6], since: since, until: until), from: below, direction: .older,
      inclusive: false, limit: Self.pageLimit)
    learnProfiles(page)
    let context = try HomeStoreReads.context(for: page, in: store) { knownProfiles.contains($0) }
    learnProfiles(context)
    var result = HomeStorePage(events: page, context: context, cut: page.count == Self.pageLimit)
    result.muted = mutes.verdict(on: page + context)
    return result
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
    page.muted = mutes.verdict(on: batch + context)
    return page
  }

  /// New rules, for what a list holds and for every later read (`HomeFeed.judge`).
  public func judge(_ request: HomeMuteRequest) throws -> HomeMuteAnswer {
    dispatchPrecondition(condition: .notOnQueue(.main))
    mutes = request.rules
    return try HomeStoreReads.judge(request, in: store)
  }

  private func learnProfiles(_ events: [Event]) {
    for event in events where event.kind == 0 { knownProfiles.insert(event.pubkey) }
  }
}
