import AstrenzaCore
import FakeRelay
import Foundation
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPoolTestSupport
import StoreCore
import Testing

@testable import RelayPool
@testable import Store
@testable import Sync
@testable import SyncCore

/// The shell passes the pool's stream reports and pongs to the sync machine, and writes the live stream's piece to the
/// store when the app leaves; the next launch loads it (decision 0002, "Live coverage").
@Suite(.serialized, .hangCap)
struct SyncShellLiveCoverageTests {
  typealias Fix = SyncFixtures

  @Test func theStreamsPieceIsStoredWhenTheAppLeavesAndTheNextLaunchLoadsIt() async throws {
    let store = try GRDBStore()
    let bed = try SyncWorld.make(store: store)
    await bed.discoverAndStart()
    let author = Fix.authors[0].publicKey
    let sent = try #require(await bed.sync.machine?.relays[Fix.relayA]?.liveSent)
    // Half an hour of a quiet stream: only the sessions' pings show that the connection is open.
    await bed.advance(by: .minutes(30))
    let left = bed.unixNow
    await bed.sync.setForeground(false)
    await bed.settle()
    let stored = try CoverageSnapshot.load(
      from: store, account: Fix.account.publicKey, relays: [Fix.relayA], kinds: SyncConfig().kinds)
    let piece = try #require(stored.covered(author, on: Fix.relayA).last)
    #expect(piece.lowerBound <= sent, "the stream's piece joins the resume's coverage")
    // The last pong came at most one ping interval (two minutes) before the app left.
    #expect(piece.upperBound >= left - SyncConfig().liveOverlap - 120)
    #expect(piece.upperBound <= left - SyncConfig().liveOverlap)
    await bed.sync.stop()

    let relaunch = try SyncWorld.make(store: store)
    await relaunch.discoverAndStart()
    let loaded = try #require(await relaunch.sync.machine?.storedCoverage)
    #expect(loaded.covered(author, on: Fix.relayA).last?.upperBound == piece.upperBound)
  }

  /// A run ended while it read stored none of its streams but one whose relay came back in the middle. The next one takes
  /// everybody's gap for the absence's all the same; after a run that was left it does not.
  @Test(arguments: [false, true])
  func theNextRunKnowsWhetherThisOneWasEndedWhileItRead(left: Bool) async throws {
    let store = try GRDBStore()
    let bed = try SyncWorld.make(store: store)
    await bed.discoverAndStart()
    await bed.advance(by: .minutes(30))
    await bed.drop(Fix.relayA)
    await bed.advance(by: .minutes(5))
    if left { await bed.sync.setForeground(false) }
    await bed.sync.stop()

    let next = try SyncWorld.make(store: store)
    await next.advance(by: .minutes(120))
    await next.discoverAndStart()
    let away = try #require(await next.state.jumps.first)
    #expect(away.range.lowerBound > Fix.now + 29 * 60)
    #expect(away.began(Fix.now + 1...Fix.now + 100 * 60) == !left)
  }
}
