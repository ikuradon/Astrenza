import AstrenzaCore
import FakeRelay
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import RelayPoolTestSupport
import SyncCore
import Testing

@testable import Sync

/// What a search timeline does while its relays are down, slow or not known yet (docs/spec.md, "Timelines"): relay C
/// searches.
@Suite(.serialized, .hangCap)
struct SyncShellSearchRelaysTests {
  typealias Fix = SyncFixtures
  typealias Timeline = SyncShellSearchTimelineTests

  static let endReason = "error: live updates unavailable: too many concurrent REQs"
  static let noSearch = RelayInformationDocument(supportedNIPs: [1, 11])

  static func filter(_ relays: [RelayURL]) throws -> PostFilter {
    try #require(PostFilter(relays: relays, posts: Filter(kinds: [1], search: Timeline.words)))
  }

  /// The searches sent to the relay so far.
  static func searches(_ relay: RelayURL = Fix.relayC, in bed: SyncTestBed) -> Int {
    bed.asked(relay).joined().count { $0.search != nil }
  }

  static func change(_ relay: RelayURL = Fix.relayC, in bed: SyncTestBed, _ change: (inout FakeRelayConfig) -> Void) {
    bed.network.state.withLock { state in
      guard var fake = state.relays[relay] else { return }
      change(&fake.config)
      state.relays[relay] = fake
    }
  }

  /// Two of three relays are down, and each of their attempts to connect fails. The third is asked no oftener for that:
  /// not at all where it listed what fits best, and ever later where it ends its searches.
  @Test(arguments: [true, false])
  func relaysThatAreDownDoNotMakeTheOtherBeAskedAgain(sortsByFit: Bool) async throws {
    let bed = try await Timeline.world([200, 50, 300, 100].map { Timeline.post(Fix.now - $0) }) {
      $0.search.isByTime = !sortsByFit
      $0.search.endReason = sortsByFit ? nil : Self.endReason
    }
    let down = [RelayURL("wss://down-a.example.com"), RelayURL("wss://down-b.example.com")]
    _ = await bed.open(.filter(try Self.filter([Fix.relayC] + down)))
    let asked = Self.searches(in: bed)
    #expect(asked > 0)
    await bed.advance(by: .minutes(60))
    let again = Self.searches(in: bed) - asked
    #expect(sortsByFit ? again == 0 : (1..<24).contains(again), "\(again) searches in an hour")
  }

  /// The relay's information could not be read at first, so it got the words. Once it can be read and names no
  /// searches, the relay gets no more of them, whatever else it does again, and what it sent for them counts for nothing.
  @Test func aRelayThatTurnsOutNotToSearchGetsNoMoreWords() async throws {
    let bed = try await Timeline.world([Timeline.post(Fix.now - 100)], says: nil)
    let filter = try Self.filter([Fix.relayC])
    let timeline = await bed.open(.filter(filter))
    #expect(try Self.searches(in: bed) > 0 && Timeline.shown(filter, in: bed) == [Fix.now - 100])
    bed.fetcher.set(Self.noSearch, for: Fix.relayC)
    await bed.sync.setForeground(false)
    await bed.settle()
    await bed.sync.setForeground(true)
    await bed.settle()
    #expect(await bed.side.leftOut == [Fix.relayC: .doesNotSearch])
    let asked = Self.searches(in: bed)
    for _ in 0..<3 { _ = await Timeline.result(in: bed) { await timeline.refresh() } }
    // As when the user allowed it to know who reads.
    await bed.sync.routeUsable(Fix.relayC)
    await bed.settle()
    #expect(Self.searches(in: bed) == asked)
    #expect(await bed.side.leftOut == [Fix.relayC: .doesNotSearch])
    #expect(try Timeline.shown(filter, in: bed).isEmpty && Timeline.covered(filter, in: bed).isEmpty)
  }

  /// Without a network no relay's information can be read, which says nothing of the relay: it gets no words until the
  /// network is back and the relay said that it searches.
  @Test(arguments: [true, false])
  func aSearchOpenedWithoutANetworkWaitsForWhatTheRelaySays(searches: Bool) async throws {
    let bed = try await Timeline.world([Timeline.post(Fix.now - 100)], says: nil)
    await bed.sync.setNetworkPath(NetworkPathStatus(available: false, interfaces: []))
    await bed.settle()
    let filter = try Self.filter([Fix.relayC])
    _ = await bed.open(.filter(filter))
    bed.fetcher.set(searches ? Timeline.searches : Self.noSearch, for: Fix.relayC)
    await bed.sync.setNetworkPath(NetworkPathStatus(available: true, interfaces: ["wifi"]))
    await bed.settle()
    await bed.advance(by: .seconds(5))
    #expect((Self.searches(in: bed) > 0) == searches)
    #expect(await bed.side.leftOut == (searches ? [:] : [Fix.relayC: .doesNotSearch]))
    #expect(try Timeline.shown(filter, in: bed) == (searches ? [Fix.now - 100] : []))
  }

  /// A pull asks a relay that was set aside again. What is said of it stays until it answers, and goes with an answer it
  /// can be read by.
  @Test func whatIsSaidOfARelayHoldsUntilItAnswersAgain() async throws {
    let finds = [200, 50, 300, 100].map { Timeline.post(Fix.now - $0) }
    let bed = try await Timeline.world(finds) { $0.search.isByTime = false }
    let timeline = await bed.open(.filter(try Self.filter([Fix.relayC])))
    #expect(await bed.side.leftOut == [Fix.relayC: .sortsByFit])
    Self.change(in: bed) { $0.search.isByTime = true }
    let pull = Task { await timeline.refresh() }
    _ = await spin(until: {
      await bed.sync.drain()
      return await bed.side.resuming
    })
    #expect(await bed.side.leftOut == [Fix.relayC: .sortsByFit])
    _ = await Timeline.result(in: bed) { await pull.value }
    #expect(await bed.side.leftOut.isEmpty)
  }

  /// A relay that ends its searches is asked again by itself. While it is, and when it does not answer then, no marker
  /// stands over the first post: nobody knows that anything is missing there.
  @Test func askingAgainMakesNoMarker() async throws {
    let bed = try await Timeline.world([Timeline.post(Fix.now - 100)]) { $0.search.endReason = Self.endReason }
    _ = await bed.open(.filter(try Self.filter([Fix.relayC])))
    var looks = 0
    let end = bed.clock.now + .minutes(10)
    while let next = bed.host.nextFiringDeadline, next <= end {
      await bed.host.advance(to: next)
      await bed.sync.drain()
      let state = await bed.side
      if state.resuming { looks += 1 }
      #expect(state.gaps.isEmpty, "\(state.gaps) at \(bed.unixNow - Fix.now) s")
      await bed.settle()
    }
    #expect(looks == 3, "after 1, 3 and 7 minutes")
    Self.change(in: bed) { $0.neverAnswer = true }
    let asked = Self.searches(in: bed)
    await bed.advance(by: .minutes(10))
    #expect(Self.searches(in: bed) > asked)
    #expect(await bed.side.gaps.isEmpty)
  }

  /// A relay that ends its searches may close the idle connection too. Nothing is wrong with it: it is connected to
  /// again for the next look and no sooner, and is not taken for one that cannot be reached.
  @Test func aRelayThatHangsUpAfterItsAnswerIsAskedNoSooner() async throws {
    let bed = try await Timeline.world([Timeline.post(Fix.now - 100)]) { $0.search.endReason = Self.endReason }
    bed.fetcher.set(Timeline.searches, for: Fix.relayB)
    Self.change(Fix.relayB, in: bed) { $0.search.isByTime = true }
    _ = await bed.open(.filter(try Self.filter([Fix.relayB, Fix.relayC])))
    let asked = Self.searches(in: bed)
    for _ in 0..<360 {
      await bed.advance(by: .seconds(10))
      await bed.drop(Fix.relayC)
    }
    let again = Self.searches(in: bed) - asked
    #expect((1..<24).contains(again), "\(again) searches in an hour")
    let state = await bed.side
    #expect(state.leftOut.isEmpty && state.sendsNoNews == [Fix.relayC] && state.gaps.isEmpty, "\(state.leftOut)")
  }
}
