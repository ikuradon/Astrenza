import NostrKit
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// Of whom something is missing after a return is said once: by a marker when a relay of theirs answers, else in Relay
/// diagnostics (docs/spec.md, "Home").
struct SyncMachineShownGapsTests {
  typealias Fix = SyncFixtures

  enum End: CaseIterable {
    case silent, busy

    var chunk: ChunkEnd { self == .silent ? .timedOut : .closed(RelayReason("error: busy")) }
  }

  /// Three hours after the relay was read last it answers so many pages of its newest posts and none after them. In a
  /// hashtag's timeline the relays are read as its authors are.
  private static func driver(pages: Int, _ end: End, isHashtag: Bool) -> SyncDriver {
    var config = Fix.config
    config.authorsAreRelays = isHashtag
    var driver = SyncDriver(config: config)
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 300, step: 60)
    driver.failAfter[Fix.relayA] = (pages, end.chunk)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    var coverage = CoverageSnapshot(kinds: config.kinds)
    let shape = Filter(authors: [Fix.authors[0].publicKey], kinds: config.kinds).shape
    coverage.record(
      CoverageInterval(relay: Fix.relayA, shape: shape, since: Fix.now - 5 * 3600, until: Fix.now - 3 * 3600))
    var setup = Fix.setup([0: [Fix.relayA]], coverage: coverage)
    if isHashtag { setup.shownFrom = Fix.now - 5 * 3600 }
    driver.send(.start(setup))
    return driver
  }

  @Test(arguments: [0, 1], End.allCases)
  func aRelayThatSendsNewPostsButNotWhatCameBeforeHasAMarker(pages: Int, end: End) throws {
    for isHashtag in [false, true] {
      var driver = Self.driver(pages: pages, end, isHashtag: isHashtag)
      let live = try #require(driver.live.keys.first)
      driver.send(.streamServed(Fix.relayA, live))
      driver.unix += 60
      let shown = driver.machine.shownGaps(unixNow: driver.unix)
      #expect(shown.rows.map(\.lowerBound) == [Fix.now - 3 * 3600 + 1], "hashtag: \(isHashtag)")
      #expect(driver.machine.unanswered.isEmpty)
      #expect(!driver.machine.isTriedInVain(Fix.relayA))
    }
  }

  @Test(arguments: End.allCases)
  func aRelayThatOpensAndAnswersNothingHasItsPeopleAmongTheUnreachable(end: End) {
    for isHashtag in [false, true] {
      let driver = Self.driver(pages: 0, end, isHashtag: isHashtag)
      #expect(driver.live.count == 1, "the stream went out and is not served")
      #expect(driver.machine.shownGaps(unixNow: driver.unix + 60).rows.isEmpty)
      #expect(driver.machine.unanswered == [Fix.authors[0].publicKey])
      #expect(driver.machine.isTriedInVain(Fix.relayA))
    }
  }

  /// Relay diagnostics say of it what it waits for.
  @Test func aRelayThatWaitsForItsSignInIsNotUnreachable() {
    var driver = SyncDriver()
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open, authQuestionOpen: true)))
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    #expect(driver.live.count == 1 && !driver.machine.isTriedInVain(Fix.relayA))
  }
}
