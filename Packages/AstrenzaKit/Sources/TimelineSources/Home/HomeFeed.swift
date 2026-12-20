import Dispatch
import HomeTimeline
import NostrKit
import StoreCore

/// The home timeline's store reads (`HomeStoreReads`), off the main actor (decision 0002, M2b-6b): the first page and
/// the context of every batch the sync stored run on this actor, on the cooperative pool, so a read never takes a
/// frame from scrolling; only the materializer's work on what was read runs on the main actor, in the batch's tick.
/// It keeps the authors whose stored profile it already read, so a batch does not read them again (a newer profile
/// comes in a batch of its own). The reading position (UX-2) is read and saved here too, off the main actor.
public actor HomeFeed {
  private let store: any EventStore & Sendable
  private let authors: [PublicKey]
  private let positions: (any HomePositionStore)?
  private var knownProfiles: Set<PublicKey> = []

  public init(store: any EventStore & Sendable, authors: [PublicKey], positions: (any HomePositionStore)? = nil) {
    self.store = store
    self.authors = authors
    self.positions = positions
  }

  public func firstPage() throws -> HomeStorePage {
    try restoringFirstPage().page
  }

  /// The first page of a launch: with a saved reading position, read down to its post (or, when the store no longer
  /// holds that post, to the newest post read), so the restore finds it (`HomeStoreReads.firstPage(_:authors:through:)`).
  /// A position that cannot be read is no position: the timeline opens at its newest post. `placing`: a rebuild's
  /// restore of what its list shows while a fallback holds (`HomeTimelineSource.heldRebuildRestore`), read down to
  /// instead of the saved position, which names the post the fallback stands in for.
  public func restoringFirstPage(placing: HomeRestore? = nil) throws -> (page: HomeStorePage, restore: HomeRestore?) {
    dispatchPrecondition(condition: .notOnQueue(.main))
    if let placing {
      let page = try HomeStoreReads.firstPage(store, authors: authors, through: placing.through)
      learnProfiles(page.context)
      return (page, placing)
    }
    let saved = (try? positions?.homePosition()).flatMap { $0 }
    let first = try HomeStoreReads.restoringFirstPage(store, authors: authors, saved: saved)
    learnProfiles(first.page.context)
    return first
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
