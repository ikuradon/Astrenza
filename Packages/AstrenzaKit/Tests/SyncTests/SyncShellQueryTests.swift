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

/// The query stream (decision 0005, section 2; decision 0002, "Sync shell"): the local result first, then the matching
/// batches the store writes, the end after the batches stored before it; how a query ends; and its claim read back
/// after a relaunch.
@Suite(.serialized, .hangCap)
struct SyncShellQueryTests {
  typealias Fix = SyncFixtures
  typealias World = QueryWorld

  /// Before the home sync starts: one of author 0's notes is stored, relay A holds three. The stream starts with the
  /// stored note, the fetched notes come as stored batches before the end, and the query completes.
  @Test func theLocalResultComesFirstThenTheBatchesThenTheEnd() async throws {
    let bed = try await World.discovered()
    let early = Fix.authors[0].sign(createdAt: Fix.now - 2 * World.hour, kind: 1, content: "stored before")
    await bed.sync.writer.storeForTest([try #require(VerifiedEvent(verifying: early))], from: Fix.relayA)
    #expect(await bed.sync.homeRuns == false)
    let reader = await World.read(World.spec(), in: bed)
    #expect(await World.ended(reader, in: bed) == .complete)
    #expect(reader.local == [early])
    let fetched = Set(Fix.notes(Fix.authors[0], count: 3).map(\.id))
    #expect(Set(reader.storedBeforeEnd.map(\.id)) == fetched, "every fetched note before the end")
    #expect(World.queryRequests(bed).allSatisfy { $0 == Fix.relayA })
    #expect(await bed.sync.homeRuns == false, "a query does not start the home sync")
  }

  /// A batch the store writes after the stream subscribed and before it read the store reaches the stream (in the local
  /// result, the stored batches or both), and the local result still comes first.
  @Test func aBatchStoredBetweenTheSubscriptionAndTheReadReachesTheStream() async throws {
    let bed = try await World.discovered(configure: [Fix.relayA: { $0.neverAnswer = true }])
    let between = Fix.authors[0].sign(createdAt: Fix.now - World.hour, kind: 1, content: "stored in between")
    let verified = try #require(VerifiedEvent(verifying: between))
    let writer = await bed.sync.writer
    await bed.sync.holdQueryReads { await writer.storeForTest([verified], from: Fix.relayA) }
    let reader = await World.read(World.spec(), in: bed)
    await bed.settle()
    _ = await spin(until: { reader.local != nil })
    _ = await spin(until: { reader.local?.contains(between) == true || reader.stored.contains(between) })
    if case .local = reader.updates.first {} else { Issue.record("the local result is not first: \(reader.updates)") }
  }

  /// A stream takes only the events of a batch that match its query: author 1's note and an older note of author 0
  /// written in one batch with a match leave only the match.
  @Test func aStreamTakesOnlyTheEventsThatMatchIt() async throws {
    let bed = try await World.discovered(configure: [Fix.relayA: { $0.neverAnswer = true }])
    let reader = await World.read(World.spec(), in: bed)
    await bed.settle()
    let match = Fix.authors[0].sign(createdAt: Fix.now - 60, kind: 1, content: "match")
    let other = Fix.authors[1].sign(createdAt: Fix.now - 60, kind: 1, content: "another author")
    let old = Fix.authors[0].sign(createdAt: Fix.now - 7 * World.hour, kind: 1, content: "before the window")
    let batch = try [match, other, old].map { try #require(VerifiedEvent(verifying: $0)) }
    await bed.sync.writer.storeForTest(batch, from: Fix.relayB)
    _ = await spin(until: { !reader.stored.isEmpty })
    #expect(reader.stored == [match])
  }

  // MARK: - How a query ends

  /// Author 3 has no stored relay list and the home sync has not started: there is no relay to ask.
  @Test func aQueryWithoutARelayToAskEndsAtOnce() async throws {
    let bed = try await World.discovered()
    let reader = await World.read(World.spec(Fix.authors[3]), in: bed)
    #expect(await World.ended(reader, in: bed) == .partial([.noRelay]))
    #expect(World.queryRequests(bed).isEmpty)
  }

  /// Relay A refuses every request: the query ends partial for it.
  @Test func aQueryARelayRefusesEndsPartial() async throws {
    let bed = try await World.discovered(configure: [Fix.relayA: { $0.refuseAllReason = "blocked: synthetic" }])
    let reader = await World.read(World.spec(), in: bed)
    let end = await World.ended(reader, in: bed)
    guard case .partial(let reasons) = end, case .stopped(Fix.relayA, _) = reasons.first else {
      Issue.record("\(String(describing: end))")
      return
    }
  }

  /// Relay A never answers: the query ends at its deadline with what it fetched, which is nothing.
  @Test func aQueryOnASilentRelayEndsAtItsDeadline() async throws {
    let bed = try await World.discovered(configure: [Fix.relayA: { $0.neverAnswer = true }])
    let reader = await World.read(World.spec(), in: bed)
    await bed.settle()
    #expect(reader.end == nil)
    await bed.advance(by: .seconds(SyncConfig().queryTimeLimit.milliseconds / 1000))
    #expect(await World.ended(reader, in: bed) == .partial([.stopped(Fix.relayA, .timeLimit)]))
  }

  /// Of two relays one answers: the stream says so while the other is still waited for.
  @Test func aQuerySaysThatARelayAnsweredBeforeItsEnd() async throws {
    let bed = try SyncWorld.twoRelays(budget: 3, notes: Fix.notes(Fix.authors[0], count: 1))
    bed.network.setSilent(Fix.relayB)
    await bed.sync.discover()
    await bed.settle()
    let reader = await World.read(World.spec(), in: bed)
    await bed.settle()
    let answers = RelayAnswers(asked: [Fix.relayA, Fix.relayB], answered: [Fix.relayA])
    _ = await spin(until: { reader.updates.contains(.answered(answers)) })
    #expect(reader.end == nil)
    #expect(reader.stored.count == 1, "what it sent comes first")
  }

  @Test func aQueryInMobileDataModeSaysSo() async throws {
    let bed = try await World.discovered()
    await bed.sync.setMobileData(true)
    let reader = await World.read(World.spec(), in: bed)
    #expect(await World.ended(reader, in: bed) == .partial([.mobileData]))
  }

  /// In own-relays mode author 0 is read on the own relay only, which does not hold its notes.
  @Test func aQueryInOwnRelaysModeReadsOnlyTheOwnRelays() async throws {
    var settings = Fix.settings
    settings.mode = .ownRelays
    let bed = try await World.discovered(settings: settings)
    await bed.sync.startHome()
    await bed.settle()
    let reader = await World.read(World.spec(), in: bed)
    #expect(await World.ended(reader, in: bed) == .complete)
    #expect(!World.queryRequests(bed).isEmpty)
    #expect(World.queryRequests(bed).allSatisfy { $0 == Fix.own })
    #expect(reader.stored.isEmpty)
  }

  @Test func aQueryWithoutANetworkPathEndsPaused() async throws {
    let bed = try await World.discovered()
    await bed.sync.setNetworkPath(NetworkPathStatus(available: false, interfaces: []))
    let reader = await World.read(World.spec(), in: bed)
    #expect(await World.ended(reader, in: bed) == .partial([.paused(.networkPathDown)]))
    #expect(World.queryRequests(bed).isEmpty)
  }

  // MARK: - Relaunch

  /// The claim of a completed query is confirmed in the store: after a relaunch on the same store the same query reads
  /// the notes locally, asks no relay and completes.
  @Test func aConfirmedClaimIsReadBackAfterARelaunch() async throws {
    let first = try await World.discovered()
    let reader = await World.read(World.spec(), in: first)
    #expect(await World.ended(reader, in: first) == .complete)
    await first.sync.stop()
    let shape = Filter(authors: [Fix.authors[0].publicKey], kinds: SyncConfig().kinds).shape
    let stored = try first.store.completedIntervals(relay: Fix.relayA, shape: shape, account: Fix.account.publicKey)
    #expect(stored.contains { $0.lowerBound <= World.spec().since }, "\(stored)")

    let second = try SyncWorld.make(store: first.store)
    let again = await World.read(World.spec(), in: second)
    #expect(await World.ended(again, in: second) == .complete)
    #expect(Set(again.local?.map(\.id) ?? []) == Set(Fix.notes(Fix.authors[0], count: 3).map(\.id)))
    #expect(World.queryRequests(second).isEmpty, "a covered query asked a relay again")
  }
}
