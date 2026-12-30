import NostrKit
import Sync
import SyncCore

@testable import Astrenza

/// A timeline with posts of its own: its people and states are the test's, the rest is the account's sync's.
actor FakeOwnTimeline: OwnTimelineSync {
  let subject: TimelineSubject
  let shownDownTo: Int64?
  private(set) var isClosed = false
  private var people: [PublicKey]?
  private let account: FakeSync
  private let own = FakeSync()

  init(_ subject: TimelineSubject, shownDownTo: Int64?, account: FakeSync) {
    (self.subject, self.shownDownTo, self.account) = (subject, shownDownTo, account)
  }

  /// Whom it shows is known (`nil`: anybody), or changed, and how far down it covers them.
  func find(_ people: [PublicKey]?, floor: Int64? = nil, missesList: Bool = false) async {
    let changed = self.people != nil
    self.people = people
    await own.publish {
      $0.discovery.phase = .finished
      $0.discovery.missesFollowList = missesList
      $0.homeFloor = floor
      if changed { $0.discovery.followsChanges += 1 }
    }
  }

  func authors() -> [PublicKey]? { people }
  func close() { isClosed = true }
  func pull() async -> AsyncStream<RelayAnswers> { await account.pull() }
  func markStored() async -> Int { await account.markStored() }
  func fillGap(_ range: ClosedRange<Int64>, end: GapEnd) async -> GapFillResult {
    await account.fillGap(range, end: end)
  }
  func states() async -> AsyncStream<SyncState> { await own.states() }
}

extension FakeSync {
  func open(_ subject: TimelineSubject, shownDownTo: Int64?) -> any OwnTimelineSync {
    let timeline = FakeOwnTimeline(subject, shownDownTo: shownDownTo, account: self)
    opened.append(timeline)
    return timeline
  }
}
