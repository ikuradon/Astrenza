import FakeRelay
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import RelayPoolTestSupport
import StoreCore
import SyncCore
import Testing

@testable import Sync

/// Timelines with posts of their own while a relay they are read from is away (docs/spec.md, "Timelines"): a marker the
/// user can do nothing about would stand in them at every opening.
@Suite(.serialized, .hangCap)
struct SyncShellSideAwayTests {
  typealias Fix = SyncFixtures
  typealias World = SideWorld

  /// How far down the list went when it was last left.
  static let depth = Fix.now - 3000

  /// The timeline as it opens again, and the outcome of its next older hour.
  private func reopen(_ bed: SyncTestBed) async -> TimelineSync {
    let timeline = await bed.sync.openTimeline(.hashtag("nostr"), shownDownTo: Self.depth)
    await bed.settle()
    return timeline
  }

  private func loadOlder(_ timeline: TimelineSync, on bed: SyncTestBed) async -> EndSliceOutcome {
    let load = Task { await timeline.loadOlder(through: Self.depth, span: 3600, tapped: true, below: nil) }
    await bed.advance(by: .seconds(20))
    return await load.value.outcome
  }

  /// One read relay is dead, whether it was read before or never: the hashtag's timeline has no marker, when it opens
  /// and for older posts, and Relay diagnostics name the relay.
  @Test(arguments: [false, true])
  func aReadRelayThatCannotBeReachedMakesNoMarker(readBefore: Bool) async throws {
    let post = World.tagged(Fix.now - 100)
    let bed = try World.make(notes: [Fix.own: [post]], reads: [Fix.own, Fix.relayC])
    if !readBefore { bed.network.setReachable(Fix.relayC, false) }
    await bed.discoverAndStart()
    if readBefore {
      await reopen(bed).close()
      await bed.settle()
      bed.network.setReachable(Fix.relayC, false)
      await bed.drop(Fix.relayC)
    }
    let timeline = await reopen(bed)
    var state = await bed.side
    #expect(try bed.store.event(id: post.id) != nil)
    #expect(state.plan?.relays.contains(Fix.relayC) == true, "it was not given up yet")
    #expect(state.gaps.isEmpty && state.reachedGaps?.isEmpty == true, "\(state.gaps)")
    #expect(state.leftOut == [Fix.relayC: .unrouted(.unreachable)])
    guard case .answered(_, _, unreachable: true) = await loadOlder(timeline, on: bed) else {
      Issue.record("the last row says that a relay did not answer")
      return
    }
    state = await bed.side
    #expect(state.gaps.isEmpty, "\(state.gaps)")
  }

  /// One read relay wants to know who is reading, which a read-only account cannot tell it.
  @Test func aReadRelayThatWantsAuthOfAReadOnlyAccountIsNamedWithTheReason() async throws {
    let bed = try World.make(reads: [Fix.own, Fix.relayC], configure: [Fix.relayC: SyncShellAuthTests.wantsAuth])
    await bed.discoverAndStart()
    _ = await reopen(bed)
    #expect(await bed.side.leftOut == [Fix.relayC: .noSigner])
  }

  /// What a relay that was read before missed while it was away is marked once it is back, and not before.
  @Test func aReadRelayMakesItsMarkerOnceItIsBack() async throws {
    let bed = try World.make(reads: [Fix.own, Fix.relayC], configure: [Fix.relayC: { $0.silentCap = 4 }])
    await bed.discoverAndStart()
    _ = await reopen(bed)
    bed.network.setReachable(Fix.relayC, false)
    await bed.drop(Fix.relayC)
    let before = await bed.side.gaps
    let missed = (1...30).map { World.tagged(Fix.now + Int64($0)) }
    bed.network.store(missed, on: Fix.relayC)
    await bed.advance(by: .seconds(5))
    #expect(await bed.side.gaps == before)
    #expect(await bed.side.leftOut.keys.sorted() == [Fix.relayC])
    bed.network.setReachable(Fix.relayC, true)
    await bed.advance(by: .seconds(40))
    let state = await bed.side
    #expect(state.leftOut.isEmpty)
    let gap = try #require(state.gaps.last)
    #expect(gap.lowerBound >= Fix.now - 60 && state.reachedGaps?.contains(gap) == true, "\(state.gaps)")
  }

  /// The relay of one person is dead. Their posts are missing as they are in Home, and the timeline can tell that no
  /// relay it reached has them, so that no marker stands beside the post being read.
  @Test func aPersonWhoseRelayIsNotReachedIsMissingAsInHome() async throws {
    let notes = Fix.notes(Fix.authors[1], count: 30)
    let bed = try World.make(notes: [Fix.relayB: notes], configure: [Fix.relayB: { $0.silentCap = 4 }])
    bed.network.setReachable(Fix.relayB, false)
    await bed.discoverAndStart()
    _ = await bed.open(.home(of: World.person.publicKey))
    let start = try #require(await bed.sync.side?.machine?.windowStart)
    var state = await bed.side
    #expect(state.gaps == [start...bed.unixNow] && state.authorsWithGaps == 1, "\(state.gaps)")
    #expect(state.reachedGaps == [])
    bed.network.setReachable(Fix.relayB, true)
    await bed.advance(by: .seconds(10))
    state = await bed.side
    #expect(!state.gaps.isEmpty && state.reachedGaps == state.gaps, "\(state.gaps)")
  }
}
