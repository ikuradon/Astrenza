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

/// A background discovery on the sessions and slots the home sync holds (decision 0002, "Launch from the stored
/// discovery snapshot"): a session closed under its fetch ends the fetch and cuts the run short, a live stream that holds
/// a relay's only slot yields it, and a run cut short does not count as finished for pull to refresh's 15-minute rule.
@Suite(.serialized, .hangCap)
struct SyncShellSharedSessionTests {
  typealias Fix = SyncFixtures
  typealias Launch = SyncShellLaunchTests

  static func silence(_ relays: [RelayURL], in bed: SyncTestBed) {
    for relay in relays { bed.network.state.withLock { $0.relays[relay]?.config.neverAnswer = true } }
  }

  /// One follow on relays A and B, launched from the snapshot a first run saved, with the bootstrap relays outside the
  /// home plan.
  static func twoRelaysLaunched(
    silent: [RelayURL] = [], changes: [Event] = [], adjust: @escaping (inout SyncSettings) -> Void = { _ in }
  ) async throws -> SyncTestBed {
    let first = try SyncWorld.twoRelays(budget: 3, adjust: adjust)
    await first.discoverAndStart()
    await first.sync.stop()
    let bed = try SyncWorld.twoRelays(budget: 3, store: first.store, adjust: adjust)
    silence(silent, in: bed)
    bed.network.store(changes, on: Fix.bootA)
    await bed.sync.launch()
    await bed.sync.startHome()
    await bed.settle()
    return bed
  }

  /// Boot B (a bootstrap relay in the home plan for author 3) does not answer discovery's first fetch. Mobile data mode
  /// drops it from the plan and closes its session under the fetch: the fetch fails instead of waiting for an answer
  /// that cannot come, the discovery goes on (boot B answers its next fetches) and the run ends cut short.
  @Test func aReplanThatClosesADiscoveryFetchsSessionCutsTheRunShort() async throws {
    let (store, _) = try await Launch.firstRun()
    var settings = Fix.settings
    settings.limitsRelays = true
    settings.mobileDataBudget = 1
    let bed = try SyncWorld.make(configure: [Fix.bootB: { $0.neverAnswer = true }], settings: settings, store: store)
    await bed.sync.launch()
    await bed.sync.startHome()
    await bed.settle()
    #expect(await bed.sync.discoveryFetches.values.contains(Fix.bootB), "no discovery fetch waits on relay B")
    #expect(await bed.sync.sessions[Fix.bootB] == .outbox)
    let saved = try Launch.snapshot(store)
    bed.network.state.withLock { $0.relays[Fix.bootB]?.config.neverAnswer = false }
    await bed.sync.setMobileData(true)
    await bed.settle()
    try #require(await bed.sync.machine?.plan.relays.contains(Fix.bootB) == false, "the replan kept relay B")
    let state = await bed.state
    #expect(state.discovery.background == nil, "the background discovery waits for a closed session")
    #expect(await bed.sync.discoveryRunning == false)
    #expect(state.notes.contains(.backgroundDiscoveryCutShort))
    #expect(state.discovery.changes == 0)
    #expect(try Launch.snapshot(store) == saved, "a result cut short was saved")
    #expect(await bed.sync.discoveryFetches.isEmpty)
  }

  /// Three sockets: the home plan (own relay and relay A, mobile data on) holds two, the background discovery's fetch on
  /// boot A (which never answers) the third, and boot B's fetch waits. Mobile data off adds relay B to the plan, which
  /// takes boot A's busy socket: boot A's fetch fails, boot B's is placed (and finds no socket), and the run ends cut
  /// short.
  @Test func aHomeSessionThatTakesABusyDiscoverySocketCutsTheRunShort() async throws {
    let bed = try await Self.twoRelaysLaunched(silent: [Fix.bootA, Fix.bootB]) {
      $0.limitsRelays = true
      $0.mobileDataBudget = 2
      $0.socketCap = 3
      $0.mobileData = true
    }
    #expect(await bed.sync.discoveryFetches.values.contains(Fix.bootA), "no discovery fetch runs on boot A")
    #expect(await bed.sync.waitingDiscovery.contains { $0.0 == Fix.bootB }, "boot B's fetch does not wait")
    await bed.sync.setMobileData(false)
    await bed.settle()
    let sessions = await bed.sync.sessions
    #expect(sessions[Fix.relayB] != nil, "relay B got no session")
    #expect(sessions[Fix.bootA] == nil)
    let state = await bed.state
    #expect(state.discovery.background == nil, "the background discovery waits for a closed session")
    #expect(state.notes.contains(.backgroundDiscoveryCutShort))
    #expect(await bed.sync.waitingDiscovery.isEmpty)
    #expect(await bed.sync.discoveryFetches.isEmpty)
  }

  /// Whether pictures wait for a tap reaches every list by the state, also when mobile data mode stays as it is, and is
  /// no matter of the relays: the plan stays the small one.
  @Test func whetherPicturesWaitTravelsWithTheStateAlone() async throws {
    let bed = try await Self.twoRelaysLaunched(silent: []) { ($0.limitsRelays, $0.mobileDataBudget) = (true, 1) }
    await bed.sync.setMobileData(true, picturesWait: false)
    await bed.settle()
    var states = await bed.sync.states().makeAsyncIterator()
    let first = try #require(await states.next())
    #expect(first.mobileData && !first.picturesWait)
    let plan = await bed.sync.machine?.plan.relays
    #expect(plan?.count == 1)
    await bed.sync.setMobileData(true, picturesWait: true)
    let second = try #require(await states.next())
    #expect(second.mobileData && second.picturesWait)
    #expect(await bed.sync.machine?.plan.relays == plan)
  }

  /// Boot A, a relay of the home plan, holds one subscription at a time, and the live stream holds it: the background
  /// discovery's fetch there would queue behind the stream for good. The stream yields the slot, the fetch runs and the
  /// discovery finishes, and the stream goes out again.
  @Test func aLiveStreamYieldsTheOnlySlotToABackgroundDiscoveryFetch() async throws {
    let (store, _) = try await Launch.firstRun()
    let bed = try SyncWorld.make(configure: [Fix.bootA: { $0.maxSubscriptions = 1 }], store: store)
    await bed.sync.launch()
    await bed.sync.startHome()
    await bed.settle()
    // The pool learns the one slot from the relay's refusal and sends again after its back-off.
    await bed.advance(by: .seconds(60))
    #expect(await bed.sync.machine?.plan.relays.contains(Fix.bootA) == true)
    #expect(Launch.discoveryRequests(bed) > 0)
    let state = await bed.state
    #expect(state.discovery.background == nil, "the discovery fetch waits behind the live stream")
    #expect(!state.notes.contains(.backgroundDiscoveryCutShort))
    #expect(state.discovery.source == .discovery)
    #expect(await bed.sync.machine?.relays[Fix.bootA]?.live != nil, "the live stream did not go out again")
  }

  /// What the client sent the relay, in order: a stream REQ (home kinds, no upper end), a discovery fetch's REQ (other
  /// kinds), and the CLOSE of a discovery fetch.
  enum Frame: Equatable {
    case stream
    case fetch
    case fetchClosed
  }

  static func frames(to relay: RelayURL, in bed: SyncTestBed) -> [Frame] {
    var connections: Set<Int> = []
    var fetches: Set<String> = []
    var frames: [Frame] = []
    for action in bed.transport.actions {
      switch action {
      case .open(let connection, let url) where url == relay.string: connections.insert(connection)
      case .send(let connection, let text) where connections.contains(connection):
        switch try? ClientMessage(json: Array(text.utf8)) {
        case .req(_, let filters) where filters.contains { $0.kinds?.contains(1) == true }:
          if filters.allSatisfy({ $0.until == nil }) { frames.append(.stream) }
        case .req(let id, _):
          fetches.insert(id)
          frames.append(.fetch)
        case .close(let id) where fetches.contains(id): frames.append(.fetchClosed)
        default: continue
        }
      default: continue
      }
    }
    return frames
  }

  /// Boot A holds one subscription at a time, and the background discovery fetches there in several steps: once the
  /// first fetch ran, the stream stays away until the run ends and goes out again once, not between the steps (each
  /// time a CLOSE and a REQ of the stream, and seconds without it).
  @Test func aLiveStreamYieldsOnceForTheWholeRun() async throws {
    let (store, _) = try await Launch.firstRun()
    let bed = try SyncWorld.make(configure: [Fix.bootA: { $0.maxSubscriptions = 1 }], store: store)
    await bed.sync.launch()
    await bed.sync.startHome()
    await bed.settle()
    await bed.advance(by: .seconds(60))
    try #require(await bed.state.discovery.background == nil, "the discovery did not finish")
    #expect(await bed.sync.machine?.relays[Fix.bootA]?.live != nil, "the live stream did not go out again")
    let frames = Self.frames(to: Fix.bootA, in: bed)
    let firstRan = try #require(frames.firstIndex(of: .fetchClosed), "no discovery fetch ran on boot A")
    let after = frames[firstRan...]
    try #require(after.filter { $0 == .fetch }.count >= 2, "the run fetched on boot A in one step: \(frames)")
    #expect(after.filter { $0 == .stream }.count == 1, "the stream went out between the run's steps: \(frames)")
    #expect(after.last == .stream, "the stream did not go out after the run: \(frames)")
  }

  /// A run cut short (no socket left for its fetches: the home plan holds the cap) is not a finished discovery: a pull to
  /// refresh within 15 minutes runs one again.
  @Test func aRunCutShortDoesNotCountForTheFifteenMinuteRule() async throws {
    let bed = try await Self.twoRelaysLaunched { $0.socketCap = 3 }
    #expect(await bed.state.notes.contains(.backgroundDiscoveryCutShort), "the run was not cut short")
    #expect(await bed.sync.discoveryRunning == false)
    await bed.advance(by: .seconds(60))
    let before = await bed.sync.discoveryRequests
    try await SyncShellLaunchLifecycleTests.pull(bed)
    #expect(await bed.sync.discoveryRequests > before, "the pull ran no discovery after a run cut short")
  }

  /// The background discovery finds author 0 now writing to boot B, whose session it holds with the discovery role. The
  /// swap adds boot B to the home plan; once the discovery's fetches ended, boot B is opened again as an outbox relay
  /// (a discovery session is not one of the home plan's) and its live stream goes out.
  @Test func aRelayTheSwapAddsUnderADiscoverySessionIsReopenedWithItsPlanRole() async throws {
    let bed = try await Self.twoRelaysLaunched(changes: [
      Fix.authors[0].sign(
        createdAt: Fix.now - 100, kind: 10_002, tags: [["r", Fix.bootB.string, "write"]], content: "")
    ])
    #expect(await bed.state.discovery.changes == 1, "no swap")
    #expect(await bed.sync.machine?.plan.relays.contains(Fix.bootB) == true)
    #expect(await bed.sync.sessions[Fix.bootB] == .outbox)
    #expect(await bed.sync.machine?.relays[Fix.bootB]?.live != nil, "boot B's live stream did not go out")
  }

  /// The account now reads relay A too: the swap makes the outbox relay A one of its own read relays, and its session
  /// is opened again with the own role (kept open, not connected on demand).
  @Test func aRelayThatBecomesAnOwnReadRelayIsReopenedAsOwn() async throws {
    let bed = try await Self.twoRelaysLaunched(changes: [
      Fix.account.sign(
        createdAt: Fix.now - 100, kind: 10_002,
        tags: [["r", Fix.own.string, "read"], ["r", Fix.relayA.string, "read"]],
        content: "")
    ])
    #expect(await bed.state.discovery.changes == 1, "no swap")
    #expect(await bed.sync.sessions[Fix.relayA] == .own)
    #expect(await bed.sync.machine?.relays[Fix.relayA]?.live != nil, "relay A's live stream did not go out")
  }
}
