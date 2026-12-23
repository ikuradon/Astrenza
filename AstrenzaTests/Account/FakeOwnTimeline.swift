import NostrKit
import Sync
import SyncCore

@testable import Astrenza

/// A timeline with posts of its own: its people and states are the test's, the rest is the account's sync's.
actor FakeOwnTimeline: OwnTimelineSync {
  let subject: TimelineSubject
  private(set) var isClosed = false
  private var people: [PublicKey]?
  private let account: FakeSync
  private let own = FakeSync()

  init(_ subject: TimelineSubject, account: FakeSync) { (self.subject, self.account) = (subject, account) }

  /// Whom it shows is known (`nil`: anybody), or changed.
  func find(_ people: [PublicKey]?) async {
    let changed = self.people != nil
    self.people = people
    await own.publish {
      $0.discovery.phase = .finished
      if changed { $0.discovery.followsChanges += 1 }
    }
  }

  func authors() -> [PublicKey]? { people }
  func close() { isClosed = true }
  func refresh() async -> Int { await account.refresh() }
  func fillGap(_ range: ClosedRange<Int64>, end: GapEnd) async -> GapFillResult {
    await account.fillGap(range, end: end)
  }
  func states() async -> AsyncStream<SyncState> { await own.states() }
}
