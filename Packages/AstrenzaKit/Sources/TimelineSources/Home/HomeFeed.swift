import Dispatch
import HomeTimeline
import NostrKit
import StoreCore
import SyncCore

/// What Home opens with (`HomeFeed.restoringWindow(placing:limit:)`).
public struct HomeOpening: Sendable {
  public let window: HomeStoreWindow
  public let restore: HomeRestore?
  /// No position was ever saved: an account's first launch. Not when one could not be read.
  public let isFirst: Bool
}

/// The home timeline's store reads (`HomeStoreReads`), off the main actor (decision 0002, M2b-6b): the first page and
/// the context of every batch the sync stored run on this actor, on the cooperative pool, so a read never takes a
/// frame from scrolling; only the materializer's work on what was read runs on the main actor, in the batch's tick.
/// It keeps the authors whose stored profile it already read, so a batch does not read them again (a newer profile
/// comes in a batch of its own). The reading position (UX-2) is read and saved here too, off the main actor.
public actor HomeFeed {
  private let store: any EventStore & Sendable
  private let authors: [PublicKey]
  /// The account: what it wrote itself is not unread.
  private let account: PublicKey?
  private let positions: (any HomePositionStore)?
  /// Every read is judged by these, here off the main actor: a mute may be a regular expression over a whole post.
  private var mutes: MuteRules
  /// What the posts of a timeline of anybody's are folded by; `nil`: nothing.
  private var spam: SpamRules?
  /// What a timeline the user defined shows of these posts; `nil`: all of them.
  private let condition: HomeCondition?
  /// What a condition that asks for a language found out, kept by the timeline: a rebuild reads with another feed.
  private let languages: PostLanguages
  /// The timeline shows what relays were asked for in its name instead, whoever wrote it.
  private let subject: TimelineSubject?
  /// The numbers of the last counts asked for: a longer walk that a newer one overtook ends.
  private var (lastSpanCount, lastRangeCount) = (0, 0)
  private var knownProfiles: Set<PublicKey> = []
  /// The list it reads for was left (`leave()`).
  private var isLeft = false

  public init(
    store: any EventStore & Sendable, authors: [PublicKey], account: PublicKey? = nil,
    mutes: MuteRules = .none, condition: HomeCondition? = nil, languages: PostLanguages = PostLanguages(),
    subject: TimelineSubject? = nil, spam: SpamRules? = nil, positions: (any HomePositionStore)? = nil
  ) {
    self.store = store
    self.authors = authors
    self.account = account
    self.mutes = mutes
    self.condition = condition
    self.languages = languages
    self.subject = subject?.asked == nil ? nil : subject
    self.spam = spam
    self.positions = positions
  }

  private var narrowed: HomeNarrowReads? {
    let posts = subject?.asked
    guard condition != nil || posts != nil else { return nil }
    return HomeNarrowReads(
      store: store, posts: posts ?? Filter(authors: authors, kinds: [1, 6]), seenOn: subject?.seenOn ?? [],
      account: account, mutes: mutes, condition: condition, languages: languages, pause: { try await self.pause() })
  }

  /// What a search in the list goes through.
  public nonisolated var scope: SearchScope {
    SearchScope(
      posts: subject?.asked ?? Filter(authors: authors, kinds: [1, 6]), seenOn: subject?.seenOn ?? [],
      condition: condition ?? HomeCondition(), languages: languages, account: account)
  }

  /// Between two steps of a walk through the store, which a list with few posts far apart makes long: what waits for the
  /// feed goes first, above all the place of a list that is left, and the walks of a list that was left end.
  private func pause() async throws {
    await Task.yield()
    guard !isLeft else { throw CancellationError() }
    try Task.checkCancellation()
  }

  /// Another timeline took the place of this one: what it still reads ends. Its place is saved all the same.
  public func leave() { isLeft = true }

  public func firstPage() throws -> HomeStorePage {
    dispatchPrecondition(condition: .notOnQueue(.main))
    var page = try HomeStoreReads.firstPage(store, authors: authors)
    page.muted = verdict(on: page.events, page.context)
    learnProfiles(page.context)
    return page
  }

  private func verdict(on posts: [Event], _ context: [Event]) -> HomeMuteVerdict {
    mutes.verdict(on: posts, context: context, spam: spam)
  }

  /// The window of a launch (decision 0005, section 6): with a saved reading position, the posts at and below its post
  /// (or, when the store no longer holds that post, the newest post read), the posts above it and, when those do not
  /// reach the newest post, the newest page with the stored posts between counted (`HomeStoreReads.window`), so the
  /// restore finds its post however many posts are above it. A position that cannot be read is no position: the
  /// timeline opens at its newest post, but not as a first launch (`HomeOpening.isFirst`). `placing`: a rebuild's restore of what its list shows while a fallback holds
  /// (`HomeTimelineSource.heldRebuildRestore`), read around instead of the saved position, which names the post the
  /// fallback stands in for.
  ///
  /// `limit`: for a list with posts of its own, where its sync began to cover them (`SyncState.homeFloor`). What the
  /// store holds below, it holds for Home or a profile, of some of these people only, so it shows once the relays were
  /// asked for the others' too: when the list was there before (`HomeSavedPosition.floor`), or comes down to it.
  public func restoringWindow(placing: HomeRestore? = nil, limit: Int64? = nil) async throws -> HomeOpening {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let saved = Result { try placing?.saved ?? positions?.homePosition() }
    var restore = placing ?? (try? saved.get()).map { HomeStoreReads.restore($0, in: store) }
    let limit = limit.map { min($0, restore?.saved.floor ?? $0) }
    if let limit, let place = restore?.through, place.createdAt < limit { restore = nil }
    let isFirst = if case .success(nil) = saved { true } else { false }
    return HomeOpening(window: try await window(restore, limit: limit), restore: restore, isFirst: isFirst)
  }

  /// For a list that shows Home as it was at `second`: the newest of these posts that is no newer than that becomes the
  /// place it opens at, unless it has one already. `home`: where Home's own place is kept. What counts as read there
  /// counts here, and that place is only read.
  public func begin(at second: Int64, readAs home: (any HomePositionStore)?) {
    dispatchPrecondition(condition: .notOnQueue(.main))
    guard let positions, (try? positions.homePosition()) == nil, !authors.isEmpty,
      let post = try? store.timelineEvents(
        matching: Filter(authors: authors, kinds: [1, 6], until: second, limit: 1)
      ).first
    else { return }
    let read = try? home?.homePosition()
    try? positions.saveHomePosition(
      HomeSavedPosition(post: post.id, offset: 0, marker: read?.marker, unreadRange: read?.unreadRange))
  }

  private func window(_ restore: HomeRestore?, limit: Int64?) async throws -> HomeStoreWindow {
    if let narrowed {
      var window = try await narrowed.window(around: restore?.through, marker: restore?.marker, limit: limit)
      window.read.reading = restore?.through?.id
      return judged(window)
    }
    return judged(
      try HomeStoreReads.window(
        store, authors: authors, account: account, muted: mutes.people, around: restore?.through,
        marker: restore?.marker, limit: limit))
  }

  private func judged(_ window: HomeStoreWindow) -> HomeStoreWindow {
    var window = window
    window.read.muted = verdict(on: window.posts, window.read.context)
    learnProfiles(window.read.context)
    return window
  }

  /// A tap on the scan row: its page and the span's counts after it, in one call (`HomeStoreReads.scan`).
  public func scan(_ request: HomeScanRequest) async throws -> HomeScanRead {
    dispatchPrecondition(condition: .notOnQueue(.main))
    var read =
      try await narrowed?.scan(request)
      ?? HomeStoreReads.scan(store, authors: authors, account: account, muted: mutes.people, request: request)
    read.muted = verdict(on: read.page, read.context)
    learnProfiles(read.context)
    return read
  }

  /// The next page at the end of the list (`HomeStoreReads.older`).
  public func older(_ request: HomeOlderRequest) async throws -> HomeOlderPage {
    dispatchPrecondition(condition: .notOnQueue(.main))
    var page =
      try await narrowed?.older(request) { knownProfiles.contains($0) }
      ?? HomeStoreReads.older(store, authors: authors, request: request) { knownProfiles.contains($0) }
    page.muted = verdict(on: page.events, page.context)
    learnProfiles(page.context)
    return page
  }

  /// The span's counts read again (`HomeStoreReads.spanCounts`).
  public func spanCounts(_ request: HomeSpanCountRequest) async throws -> HomeSpanCounts {
    dispatchPrecondition(condition: .notOnQueue(.main))
    if narrowed != nil {
      lastSpanCount = request.number
      let count = try await walk(.init(place: request.above, lower: request.below, marker: request.marker)) {
        self.lastSpanCount == request.number
      }
      return count.spanCounts
    }
    return try HomeStoreReads.spanCounts(
      store, authors: authors, account: account, muted: mutes.people, request: request)
  }

  /// The unread range's count (`HomeStoreReads.rangeCount`).
  public func rangeCount(_ request: HomeRangeCountRequest) async throws -> Int {
    dispatchPrecondition(condition: .notOnQueue(.main))
    if narrowed != nil {
      lastRangeCount = request.number
      return try await walk(.init(place: request.range.upper, lower: request.range.lower)) {
        self.lastRangeCount == request.number
      }.unread
    }
    return try HomeStoreReads.rangeCount(
      store, authors: authors, account: account, muted: mutes.people, request: request)
  }

  /// A count of a list with a condition, which reads every post it passes: a step at a time, so what the sync stores
  /// meanwhile does not wait for it.
  private func walk(_ count: HomeNarrowReads.Count, while isNewest: () -> Bool) async throws -> HomeNarrowReads.Count {
    var count = count
    while !count.isDone {
      try narrowed?.step(&count)
      try await pause()
      guard isNewest() else { throw CancellationError() }
    }
    return count
  }

  /// Saves the reading position. A position that cannot be saved leaves the one saved before.
  public func save(_ position: HomeSavedPosition) {
    try? positions?.saveHomePosition(position)
  }

  /// The context of a batch (`HomeStoreReads.context`); throws when the store cannot be read, and the batch then shows
  /// without it.
  public func context(for batch: [Event]) throws -> [Event] {
    dispatchPrecondition(condition: .notOnQueue(.main))
    learnProfiles(batch)
    let context = try HomeStoreReads.context(for: batch, in: store) { knownProfiles.contains($0) }
    learnProfiles(context)
    return context
  }

  /// A batch with its context and the verdict on both; of a list with a condition, only the posts that fit.
  public func judged(_ batch: [Event]) throws -> HomeStorePage {
    learnProfiles(batch)
    let sorted = try narrowed?.batch(batch) ?? HomeNarrowReads.Batch(events: batch)
    // Of the rest a row may draw one: the post of a repost, looked up. It comes with its author and its quote.
    let context = try context(for: sorted.events + sorted.rest) + sorted.rest
    var page = HomeStorePage(events: sorted.events, context: context, cut: false)
    page.muted = verdict(on: sorted.events, context)
    page.waiting = sorted.waiting
    return page
  }

  /// A batch whose context could not be read: it shows without, as judged by no rules, so the list judges again
  /// (`HomeTimelineSource.check`). Whether its posts fit a condition cannot be told then: they come at the next launch.
  public nonisolated func unread(_ batch: [Event]) -> HomeStorePage {
    let isWhole = condition == nil && subject == nil
    let events = isWhole ? batch : batch.filter { $0.kind != 1 && $0.kind != 6 }
    return HomeStorePage(events: events, context: [], cut: false)
  }

  /// New rules, for what the list holds (`HomeStoreReads.judge`) and for every later read. `rules`: by whom the account
  /// follows now, when that is known.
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
