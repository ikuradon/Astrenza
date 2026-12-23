import Dispatch
import HomeTimeline
import NostrKit
import StoreCore

/// The store reads of Mentions (docs/spec.md), off the main actor like Home's (`HomeFeed`): what others wrote to the
/// account or did with its posts, with what showing it needs and the verdict of the mutes. One rule says what counts
/// (`members(_:)`), for the list and for the badge alike.
public actor MentionsFeed {
  private let store: any EventStore & Sendable
  private let account: PublicKey
  private var mutes: MuteRules
  private var knownProfiles: Set<PublicKey> = []

  static let pageLimit = 100

  public init(store: any EventStore & Sendable, account: PublicKey, mutes: MuteRules = .none) {
    self.store = store
    self.account = account
    self.mutes = mutes
  }

  /// The next stored entries below `below` (`nil`: the newest), down to `since` (inclusive; `nil`: all of them), with
  /// their context. `cut`: more may follow the last one.
  public func page(below: TimelineCursor?, since: Int64? = nil) throws -> HomeStorePage {
    dispatchPrecondition(condition: .notOnQueue(.main))
    var entries: [Event] = []
    var (cursor, cut) = (below, true)
    // Not every event that names the account counts, and a page without any would look like the end.
    while cut, entries.count < Self.pageLimit {
      let read = try events(below: cursor, since: since)
      cursor = read.last.map { TimelineCursor($0) }
      cut = read.count == Self.pageLimit
      entries += try members(read)
    }
    return try complete(entries, with: [], contextOf: entries, cut: cut)
  }

  /// The entries of a batch the sync stored. Everything else of it goes with their context, and with its own: a profile,
  /// a deletion or a quoted note may be what a shown row waits for, and none of it may become a row.
  public func judged(_ batch: [Event]) throws -> HomeStorePage {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let entries = try members(batch)
    let ids = Set(entries.map(\.id))
    return try complete(entries, with: batch.filter { !ids.contains($0.id) }, contextOf: batch, cut: false)
  }

  /// New rules, for what the list holds and for every later read (`HomeFeed.judge`).
  public func judge(_ request: HomeMuteRequest) throws -> HomeMuteAnswer {
    dispatchPrecondition(condition: .notOnQueue(.main))
    mutes = request.rules
    return try HomeStoreReads.judge(request, in: store, mentions: true)
  }

  public func setMutes(_ rules: MuteRules) { mutes = rules }

  /// How many entries came after `seen`, `cap` at most: those the list shows, so not the muted ones and not those their
  /// authors deleted. One dated after `now` counts once its time came: nobody could see past it until then.
  public func newCount(after seen: TimelineCursor, now: Int64, cap: Int) throws -> Int {
    dispatchPrecondition(condition: .notOnQueue(.main))
    var cursor: TimelineCursor?
    var (count, more) = (0, true)
    while more, count < cap {
      let read = try events(below: cursor, since: seen.createdAt, until: now)
      cursor = read.last.map { TimelineCursor($0) }
      more = read.count == Self.pageLimit
      let entries = try members(read.filter { TimelineCursor($0).lists(before: seen) })
      guard !entries.isEmpty else { continue }
      let context = try HomeStoreReads.context(for: entries, in: store, activity: true) { _ in true }
      let muted = mutes.muted(amongMentions: entries + context)
      count += entries.filter { !muted.contains($0.id) && !Self.isDeleted($0, by: context) }.count
    }
    return min(count, cap)
  }

  /// NIP-09: only its author takes an event back.
  private static func isDeleted(_ entry: Event, by events: [Event]) -> Bool {
    events.contains { event in
      event.kind == 5 && event.pubkey == entry.pubkey
        && event.tags.contains { $0.name == "e" && $0.value == entry.id.hex }
    }
  }

  private func events(below: TimelineCursor?, since: Int64?, until: Int64? = nil) throws -> [Event] {
    let filter = Filter(kinds: [1, 6, 7], tagValues: ["p": [account.hex]], since: since, until: until)
    return try store.timelinePage(
      matching: filter, from: below, direction: .older, inclusive: false, limit: Self.pageLimit)
  }

  /// What counts among `events`, in their order: notes, reposts and reactions of others that name the account; the last
  /// two only when they are about a post of the account. The stored post says whose it is; until it is stored, the tags
  /// do, which name everybody in a conversation.
  private func members(_ events: [Event]) throws -> [Event] {
    let named = events.filter { event in
      [1, 6, 7].contains(event.kind) && event.pubkey != account
        && event.tags.contains { $0.name == "p" && $0.value == account.hex }
    }
    let targets = Set(named.compactMap { HomeActivity.target(of: $0)?.id })
    let stored = targets.isEmpty ? [] : try store.events(matching: Filter(ids: targets.sorted()))
    let authors = Dictionary(stored.map { ($0.id, $0.pubkey) }) { first, _ in first }
    return named.filter { event in
      guard event.kind != 1 else { return true }
      guard HomeActivity(event: event) != nil, let target = HomeActivity.target(of: event) else { return false }
      return (authors[target.id] ?? target.author) == account
    }
  }

  private func complete(
    _ entries: [Event], with others: [Event], contextOf shown: [Event], cut: Bool
  ) throws -> HomeStorePage {
    learnProfiles(others)
    let context = try HomeStoreReads.context(for: shown, in: store, activity: true) { knownProfiles.contains($0) }
    learnProfiles(context)
    var page = HomeStorePage(events: entries, context: others + context, cut: cut)
    page.muted = mutes.verdict(onMentions: entries + page.context)
    return page
  }

  private func learnProfiles(_ events: [Event]) {
    for event in events where event.kind == 0 { knownProfiles.insert(event.pubkey) }
  }
}
