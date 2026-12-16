import DebugTimelineWorld
import Foundation
import HomeTimeline
import NostrKit
import Store
import StoreCore
import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// The home reading position in the account's store (decision 0002, UX-2). The first page of a relaunch and the
/// source's restore are the package's `HomeRestoreTests`.
@MainActor
struct HomeRestoreTests {
  typealias Fix = HomeFixtures
  let alice = Fix.key(1)
  let bob = Fix.key(2)

  private func source(_ page: [Event], context: [Event] = [], restore: HomeRestore) -> HomeTimelineSource {
    let source = HomeTimelineSource(authors: [alice, bob])
    source.start(page, context: context, cut: false)
    source.restore(restore)
    return source
  }

  private func order(_ event: Event) -> HomeOrder { HomeOrder(createdAt: event.createdAt, id: event.id) }

  /// The real relaunch path (decision 0002, UX-2): the position saved in the account's store reads back from the store
  /// file opened again, as a new process opens it, and restores the same post at the same offset. (The fixture UI test
  /// `testARelaunchRestoresTheReadingPosition` relaunches the app over such a file.)
  @Test func aPositionSavedInTheStoreReadsBackWhenTheFileIsOpenedAgain() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "home-position-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "account.sqlite").path(percentEncoded: false)
    let page = (1...5).map { Fix.event(alice, Int64($0) * 100) }
    let saved = HomeSavedPosition(post: page[2].id, offset: -37.5, marker: order(page[4]))
    do {
      let store = try GRDBStore(path: file)
      try StoredHomePosition(store: store, account: alice).saveHomePosition(saved)
    }
    let reopened = try GRDBStore(path: file)
    let read = try StoredHomePosition(store: reopened, account: alice).homePosition()
    #expect(read == saved)
    #expect(try StoredHomePosition(store: reopened, account: bob).homePosition() == nil)
    let source = source(page, restore: HomeRestore(saved: try #require(read), order: order(page[2])))
    #expect(source.pendingRestore == TimelineAnchor(rowID: HomeTimelineSource.rowID(page[2].id), offset: -37.5))
  }
}
