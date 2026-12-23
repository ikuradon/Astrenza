import Dispatch
import HomeTimeline
import NostrKit
import StoreCore

/// What Home opens with (`HomeFeed.restoringWindow(placing:)`).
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
  private var knownProfiles: Set<PublicKey> = []

  public init(
    store: any EventStore & Sendable, authors: [PublicKey], account: PublicKey? = nil,
    positions: (any HomePositionStore)? = nil
  ) {
    self.store = store
    self.authors = authors
    self.account = account
    self.positions = positions
  }

  public func firstPage() throws -> HomeStorePage {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let page = try HomeStoreReads.firstPage(store, authors: authors)
    learnProfiles(page.context)
    return page
  }

  /// The window of a launch (decision 0005, section 6): with a saved reading position, the posts at and below its post
  /// (or, when the store no longer holds that post, the newest post read), the posts above it and, when those do not
  /// reach the newest post, the newest page with the stored posts between counted (`HomeStoreReads.window`), so the
  /// restore finds its post however many posts are above it. A position that cannot be read is no position: the
  /// timeline opens at its newest post, but not as a first launch (`HomeOpening.isFirst`). `placing`: a rebuild's restore of what its list shows while a fallback holds
  /// (`HomeTimelineSource.heldRebuildRestore`), read around instead of the saved position, which names the post the
  /// fallback stands in for.
  public func restoringWindow(placing: HomeRestore? = nil) throws -> HomeOpening {
    dispatchPrecondition(condition: .notOnQueue(.main))
    if let placing {
      let window = try HomeStoreReads.window(
        store, authors: authors, account: account, around: placing.through, marker: placing.marker)
      learnProfiles(window.read.context)
      return HomeOpening(window: window, restore: placing, isFirst: false)
    }
    let saved = Result { try positions?.homePosition() }
    let first = try HomeStoreReads.restoringWindow(
      store, authors: authors, account: account, saved: try? saved.get())
    learnProfiles(first.window.read.context)
    let isFirst = if case .success(nil) = saved { true } else { false }
    return HomeOpening(window: first.window, restore: first.restore, isFirst: isFirst)
  }

  /// A tap on the scan row: its page and the span's counts after it, in one call (`HomeStoreReads.scan`).
  public func scan(_ request: HomeScanRequest) throws -> HomeScanRead {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let read = try HomeStoreReads.scan(store, authors: authors, account: account, request: request)
    learnProfiles(read.context)
    return read
  }

  /// The next page at the end of the list (`HomeStoreReads.older`).
  public func older(_ request: HomeOlderRequest) throws -> HomeOlderPage {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let page = try HomeStoreReads.older(store, authors: authors, request: request) { knownProfiles.contains($0) }
    learnProfiles(page.context)
    return page
  }

  /// The span's counts read again (`HomeStoreReads.spanCounts`).
  public func spanCounts(_ request: HomeSpanCountRequest) throws -> HomeSpanCounts {
    dispatchPrecondition(condition: .notOnQueue(.main))
    return try HomeStoreReads.spanCounts(store, authors: authors, account: account, request: request)
  }

  /// The unread range's count (`HomeStoreReads.rangeCount`).
  public func rangeCount(_ request: HomeRangeCountRequest) throws -> Int {
    dispatchPrecondition(condition: .notOnQueue(.main))
    return try HomeStoreReads.rangeCount(store, authors: authors, account: account, request: request)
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

  private func learnProfiles(_ events: [Event]) {
    for event in events where event.kind == 0 { knownProfiles.insert(event.pubkey) }
  }
}
