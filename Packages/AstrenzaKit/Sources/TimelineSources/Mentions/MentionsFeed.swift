import Dispatch
import HomeTimeline
import NostrKit
import StoreCore
import ZapCore

/// The store reads of Mentions (docs/spec.md), off the main actor like Home's (`HomeFeed`): what others wrote to the
/// account or did with its posts, with what showing it needs and the verdict of the mutes. One rule says what counts
/// (`members(_:)`), for the list and for the badge alike.
public actor MentionsFeed {
  let store: any EventStore & Sendable
  let account: PublicKey
  private(set) var mutes: MuteRules
  /// What the account's zaps are checked against; nil: nothing is known of its address yet, and no zap is listed.
  private var zaps: ZapReceiver?
  /// The receipts that were checked against it, those that count with their payment: a signature is checked once.
  private var checkedZaps: [EventID: ZapPaid?] = [:]
  /// The receipt that stands for a payment here, by the payment's hash.
  private var zapRows: [String: EventID] = [:]
  private var knownProfiles: Set<PublicKey> = []
  /// The kinds of event it lists (`MentionsShown`). The others are as if nobody had sent them.
  private let listed: [Int]

  static let pageLimit = 100
  /// What the relays are asked for, whatever the list shows of it.
  public static let kinds = [1, 6, 7] + (ZapFeature.isOn ? [ZapReceipt.kind] : [])

  public init(
    store: any EventStore & Sendable, account: PublicKey, listing kinds: Set<Int> = Set(MentionsFeed.kinds),
    mutes: MuteRules = .none, zaps: ZapReceiver? = nil
  ) {
    listed = Self.kinds.filter(kinds.contains)
    self.store = store
    self.account = account
    self.mutes = mutes
    self.zaps = zaps
  }

  /// The next stored entries below `below` (`nil`: the newest), down to `since` (inclusive; `nil`: all of them), with
  /// their context. `cut`: more may follow the last one.
  public func page(below: TimelineCursor?, since: Int64? = nil) throws -> HomeStorePage {
    dispatchPrecondition(condition: .notOnQueue(.main))
    var entries: [Event] = []
    var (cursor, cut) = (below, true)
    // Not every event that names the account counts, and a page without any would look like the end.
    while cut, entries.count < Self.pageLimit {
      let read = try events(of: listed, below: cursor, since: since)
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

  /// For every later read: whoever shows a list reads its newest entries again, and takes out what counts no more.
  public func setZaps(_ receiver: ZapReceiver?) {
    guard zaps != receiver else { return }
    (zaps, checkedZaps, zapRows) = (receiver, [:], [:])
  }

  /// The receipts among `listed` that count no more: the account has another address now, or none, or its server signs
  /// with another key.
  public func zapsGone(among listed: [EventID]) throws -> [EventID] {
    dispatchPrecondition(condition: .notOnQueue(.main))
    guard !listed.isEmpty else { return [] }
    let receipts = try store.events(matching: Filter(ids: listed, kinds: [ZapReceipt.kind]))
    let counting = Set(try members(receipts).map(\.id))
    return receipts.map(\.id).filter { !counting.contains($0) }
  }

  /// How many entries came after `seen`, `cap` at most: those the list shows.
  public func newCount(after seen: MentionsSeen, now: Int64, cap: Int) throws -> Int {
    try newEntries(after: seen, now: now, cap: cap).count
  }

  /// The entries after `seen`, the newest first, `cap` at most: those the list shows, so not the muted ones and not
  /// those their authors deleted. The one rule for the badge and for what a notification tells (`news`). One dated after
  /// `now` counts once its time came: nobody could see past it until then. `chosen`: of these kinds alone.
  func newEntries(
    after seen: MentionsSeen, now: Int64, cap: Int, of chosen: Set<Int> = Set(MentionsFeed.kinds)
  ) throws -> [Event] {
    dispatchPrecondition(condition: .notOnQueue(.main))
    var cursor: TimelineCursor?
    var (new, more): ([Event], Bool) = ([], true)
    let kinds = listed.filter(chosen.contains)
    let since = seen.oldest(of: kinds).createdAt
    while more, new.count < cap {
      let read = try events(of: kinds, below: cursor, since: since, until: now)
      cursor = read.last.map { TimelineCursor($0) }
      more = read.count == Self.pageLimit
      let entries = try members(read.filter { TimelineCursor($0).lists(before: seen[$0.kind]) })
      guard !entries.isEmpty else { continue }
      let context = try HomeStoreReads.context(for: entries, in: store, activity: true) { _ in true }
      let muted = mutes.muted(amongMentions: entries + context)
      new += entries.filter { !muted.contains($0.id) && !HomeStoreReads.isDeleted($0, by: context) }
    }
    return Array(new.prefix(cap))
  }

  private func events(
    of kinds: [Int], below: TimelineCursor?, since: Int64?, until: Int64? = nil
  ) throws -> [Event] {
    let kinds = kinds.filter { $0 != ZapReceipt.kind || zaps != nil }
    let filter = Filter(kinds: kinds, tagValues: ["p": [account.hex]], since: since, until: until)
    return try store.timelinePage(
      matching: filter, from: below, direction: .older, inclusive: false, limit: Self.pageLimit)
  }

  /// What counts among `events`, in their order: notes, reposts and reactions of others that name the account; the last
  /// two only when they are about a post of the account. The stored post says whose it is; until it is stored, the tags
  /// do, which name everybody in a conversation. And the zaps others sent it, whatever for, whose receipts count.
  private func members(_ events: [Event]) throws -> [Event] {
    let named = events.filter { event in
      listed.contains(event.kind) && event.pubkey != account
        && event.tags.contains { $0.name == "p" && $0.value == account.hex }
    }
    let targets = Set(named.compactMap { HomeActivity.target(of: $0)?.id })
    let stored = targets.isEmpty ? [] : try store.events(matching: Filter(ids: targets.sorted()))
    let authors = Dictionary(stored.map { ($0.id, $0.pubkey) }) { first, _ in first }
    let zaps = try oneForEachPayment(named.filter { $0.kind == ZapReceipt.kind })
    return named.filter { event in
      guard event.kind != 1 else { return true }
      guard event.kind != ZapReceipt.kind else { return zaps.contains(event.id) }
      guard HomeActivity(event: event) != nil, let target = HomeActivity.target(of: event) else { return false }
      return (authors[target.id] ?? target.author) == account
    }
  }

  private struct ZapPaid {
    let hash: String
    let invoicedAt: Int64
  }

  /// The receipts that count, one for each payment: a server may write several for one. The first that was judged here
  /// stays, so that no row moves. At a launch that is the oldest one stored, or a zap that was read would be news again
  /// when another receipt for it comes.
  private func oneForEachPayment(_ receipts: [Event]) throws -> Set<EventID> {
    guard let zaps, !receipts.isEmpty else { return [] }
    if checkedZaps.count >= Self.checkedLimit { (checkedZaps, zapRows) = ([:], [:]) }
    let counting = receipts.compactMap { event in paid(event, to: zaps).map { (event, $0) } }
    let new = counting.filter { zapRows[$0.1.hash] == nil }
    if let since = new.map(\.1.invoicedAt).min(), let until = new.map(\.0.createdAt).max() {
      let filter = Filter(
        authors: [zaps.receiptKey], kinds: [ZapReceipt.kind], tagValues: ["p": [account.hex]], since: since,
        until: until)
      let hashes = Set(new.map(\.1.hash))
      let all = try store.events(matching: filter) + new.map(\.0)
      for event in all.sorted(by: { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }) {
        guard let zap = paid(event, to: zaps), hashes.contains(zap.hash), zapRows[zap.hash] == nil else { continue }
        zapRows[zap.hash] = event.id
      }
    }
    return Set(counting.filter { zapRows[$0.1.hash] == $0.0.id }.map(\.0.id))
  }

  /// The payment a receipt tells of, when it counts.
  private func paid(_ receipt: Event, to receiver: ZapReceiver) -> ZapPaid? {
    if let known = checkedZaps[receipt.id] { return known }
    let zap = ZapReceipt(receipt).flatMap { $0.sender != account && $0.counts(for: receiver) ? $0 : nil }
    let paid = zap.map { ZapPaid(hash: $0.paymentHash, invoicedAt: $0.invoicedAt) }
    checkedZaps[receipt.id] = .some(paid)
    return paid
  }

  private static let checkedLimit = 5_000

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
