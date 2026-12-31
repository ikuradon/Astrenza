import AstrenzaCore
import FakeRelay
import Foundation
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import Store
import StoreCore
import SyncCore
import Testing

@testable import Sync

/// A query stream and the shell's input queue: `query()` returns with the local result whatever the queue holds, and
/// a stream that terminates or a `stop()` that comes before its fetch was joined leaves nothing running.
@Suite(.serialized, .hangCap)
struct SyncShellQueryQueueTests {
  typealias Fix = SyncFixtures
  typealias World = QueryWorld

  /// Author 1's notes (relay B), from a floor no other query of these tests uses.
  static let other = QuerySpec(
    authors: [Fix.authors[1].publicKey], kinds: SyncConfig().kinds, since: Fix.now - 5 * QueryWorld.hour)

  /// The world after discovery, with a note of author 0 stored and the input queue held in the session check of a
  /// first query's fetch.
  struct Held {
    let bed: SyncTestBed
    /// The first query's reader.
    let first: QueryReader
    let stored: Event
  }

  static func held(_ gate: Gate) async throws -> Held {
    let bed = try await World.discovered()
    let early = Fix.authors[0].sign(createdAt: Fix.now - 2 * World.hour, kind: 1, content: "stored before")
    await bed.sync.writer.storeForTest([try #require(VerifiedEvent(verifying: early))], from: Fix.relayA)
    await bed.sync.holdSessionChecks { await gate.pass() }
    let first = Returned()
    Task { await first.set(await World.read(World.spec(), in: bed)) }
    _ = await spin(until: { await gate.holding > 0 }, "the first query's fetch was not held")
    _ = await spin(until: { await first.reader != nil }, "query() waited for the input queue")
    return Held(bed: bed, first: try #require(await first.reader), stored: early)
  }

  /// The pump that handles the stream's own fetch is held: the stream is back, its local result readable.
  @Test func theStreamComesBackWithItsLocalResultWhileTheQueueIsHeld() async throws {
    let gate = Gate()
    let held = try await Self.held(gate)
    let (bed, reader) = (held.bed, held.first)
    _ = await spin(until: { reader.local != nil }, "no local result")
    #expect(reader.local == [held.stored])
    #expect(await bed.sync.pumping, "the input queue was not held")
    await gate.release()
    #expect(await World.ended(reader, in: bed) == .complete)
  }

  /// A stream that terminates before its fetch was joined starts no fetch: its `.left` comes after its `.joined`.
  @Test func aStreamThatEndsBeforeItsJoinFetchesNothing() async throws {
    let gate = Gate()
    let held = try await Self.held(gate)
    let (bed, first) = (held.bed, held.first)
    let other = await World.read(Self.other, in: bed)
    other.cancel()
    _ = await spin(until: { await bed.sync.queryStreams.alive.count == 1 }, "the second stream did not terminate")
    await gate.release()
    #expect(await World.ended(first, in: bed) == .complete)
    #expect(World.queryRequests(bed, since: Self.other.since).isEmpty, "the terminated stream fetched")
    #expect(await bed.sync.queryStreams.running.isEmpty)
  }

  /// `stop()` before a stream's fetch was joined: the stream ends, nothing is fetched for it, and the shell settles.
  @Test func aStopBeforeTheJoinEndsTheStream() async throws {
    let gate = Gate()
    let held = try await Self.held(gate)
    let (bed, first) = (held.bed, held.first)
    let other = await World.read(Self.other, in: bed)
    await bed.sync.stop()
    await gate.release()
    await bed.sync.drain()
    _ = await spin(until: { first.finished && other.finished }, "a stream did not end at the stop")
    #expect(World.queryRequests(bed, since: Self.other.since).isEmpty, "a stopped shell fetched")
  }

  /// A relay's status that was queued before the shell closed its session (the pool sends it in order, then its close)
  /// does not stay in the machine once the pool's close comes through.
  @Test func aStatusQueuedBeforeASessionsCloseDoesNotOutliveIt() async throws {
    let bed = try await World.discovered(configure: [Fix.relayA: { $0.neverAnswer = true }])
    let reader = await World.read(World.spec(), in: bed)
    await bed.settle()
    #expect(await bed.sync.sessions[Fix.relayA] == .discovery)
    reader.cancel()
    _ = await spin(until: { await bed.sync.queryStreams.alive.isEmpty }, "the first stream did not terminate")
    await bed.settle()
    let gate = Gate()
    await bed.sync.holdSessionChecks { await gate.pass() }
    let other = await World.read(Self.other, in: bed)
    _ = await spin(until: { await gate.holding > 0 }, "the second query's fetch was not held")
    await bed.host.advance(to: bed.clock.now + IdleSessions.stay)
    let key = SessionKey(relay: Fix.relayA, account: Fix.account.publicKey)
    let open = SessionStatus(
      phase: .open(since: .zero), authQuestionOpen: false,
      limits: EffectiveLimits(information: RelayInformation(), learned: LearnedLimits()),
      learned: LearnedLimits())
    await bed.sync.enqueue(.pool([.status(key, open)]))
    await gate.release()
    await bed.settle()
    #expect(await bed.sync.sessions[Fix.relayA] == nil, "the query's session stayed open")
    #expect(await bed.sync.machine?.statuses[Fix.relayA] == nil, "the closed session's status came back")
    other.cancel()
  }

  /// `stop()` came during the stream's last await, so its join is queued after the stop: a `drain()` returns. The
  /// drain runs in a task of its own: a drain that never returns cannot be cancelled, so awaiting it would hang the run.
  @Test func aJoinQueuedAfterAStopLeavesNoDrainWaiting() async throws {
    let bed = try await World.discovered()
    await bed.sync.stop()
    await bed.sync.queueJoin(1, World.spec())
    let drained = Flag()
    Task { [sync = bed.sync] in
      await sync.drain()
      await drained.set()
    }
    guard await spin(until: { await drained.value }, "drain() waited for a join queued after the stop") else { return }
    #expect(await bed.sync.inbox.isEmpty)
    #expect(World.queryRequests(bed).isEmpty, "a stopped shell fetched")
  }

  /// The join of a stream that terminated starts no fetch, even when it is handled before the stream's `.left`.
  @Test func aJoinOfAStreamNoLongerAliveStartsNoFetch() async throws {
    let bed = try await World.discovered()
    await bed.sync.joinQuery(7, World.spec())
    await bed.settle()
    #expect(await bed.sync.queryStreams.running.isEmpty)
    #expect(World.queryRequests(bed).isEmpty, "a fetch started for a stream that is gone")
  }
}

/// What a task's `query()` returned, once it did.
private actor Returned {
  var reader: QueryReader?

  func set(_ reader: QueryReader) { self.reader = reader }
}

private actor Flag {
  var value = false

  func set() { value = true }
}
