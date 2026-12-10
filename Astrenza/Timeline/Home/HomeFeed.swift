import Dispatch
import NostrKit
import StoreCore

/// The home timeline's store reads (`HomeStoreReads`), off the main actor (decision 0002, M2b-6b): the first page and
/// the context of every batch the sync stored run on this actor, on the cooperative pool, so a read never takes a
/// frame from scrolling; only the materializer's work on what was read runs on the main actor, in the batch's tick.
/// It keeps the authors whose stored profile it already read, so a batch does not read them again (a newer profile
/// comes in a batch of its own).
actor HomeFeed {
  private let store: any EventStore & Sendable
  private let authors: [PublicKey]
  private var knownProfiles: Set<PublicKey> = []

  init(store: any EventStore & Sendable, authors: [PublicKey]) {
    self.store = store
    self.authors = authors
  }

  func firstPage() throws -> HomeStorePage {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let page = try HomeStoreReads.firstPage(store, authors: authors)
    learnProfiles(page.context)
    return page
  }

  /// The context of a batch (`HomeStoreReads.context`); throws when the store cannot be read, and the batch then shows
  /// without it.
  func context(for batch: [Event]) throws -> [Event] {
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
