import AstrenzaCore
import FakeRelay
import NostrKit
import RelayCore
import RelayWorld
import StoreCore
import SyncCore
import Testing

/// The home sync when relays get in its way (decision 0002, M2b-5): limits learned late, a range stalled on an open
/// AUTH question, the app going to the background or the network path going down, and relays that require AUTH from a
/// read-only account. Seeds 1-20; every run checks the sync invariants and that the same seed gives the same log.
struct SyncStallScenarioTests {
  // MARK: - Limits learned late

  @Test(arguments: WorldStore.all, Pool.seeds)
  func limitsLearnedLateRestartThePagerAndCapsAreProvenOnce(store: WorldStore, seed: UInt64) throws {
    var random = SeededRandom(seed: seed)
    let table = [0: [0], 1: [0], 2: [1], 3: [1]]
    let (late, capped) = (SyncPool.relays[0], SyncPool.relays[1])
    let information: RelayInformation =
      random.int64(in: 0...1) == 1 ? RelayInformation(maxMessageLength: 180) : RelayInformation(maxLimit: 2)
    let silentCap = Int(random.int64(in: 2...4))
    var fillAt = 0
    var early: Set<RequestID> = []
    let world = try repeatable(seed: seed) {
      let setups = SyncPool.setups(table, relayCount: 2, seed: seed) { index, config in
        config.maxSubscriptions = 10
        if index == 0 {
          config.maxLimit = information.maxLimit
          config.maxMessageLength = information.maxMessageLength
        } else {
          config.silentCap = silentCap
        }
      }
      var world = World(seed: seed, relays: setups, signer: nil, store: try store.make())
      // The session starts without the relay's NIP-11 limits; they arrive just after the resume is planned.
      world.input(.information(RelayInformation()), to: late)
      world.broadcast(.foreground)
      world.startSync(SyncPool.setup(table), config: SyncPool.config)
      early = world.syncRequestIDs
      world.input(.information(information), to: late)
      world.run(for: .minutes(2))
      fillAt = world.syncRecords.submitted.count
      // The resume ran out of pages on the capped relay (one proof of its cap); a fill of the older history pages it
      // further with more capped pages (the second proof), and a second fill finds nothing left to page.
      for _ in 0..<2 {
        world.syncInput(.fillGap(GapFillRequest((World.epoch - 6 * 3600)...World.epoch)))
        world.run(for: .minutes(3))
      }
      return world
    }
    let problems = try world.syncViolations()
    #expect(problems.isEmpty, "seed \(seed): \(problems)")
    let sync = try #require(world.sync)
    #expect(sync.ranges.isEmpty, "seed \(seed): ranges left paging")
    #expect(sync.pageCaps.cap(relay: capped, now: world.clock.now) == silentCap, "seed \(seed)")
    // The first page went out with the default limits; the pager under it restarted with the relay's, and every page
    // asked after that stays within them.
    let laterPages = world.syncRecords.specs.filter { id, spec in
      spec.mode == .fetch && world.syncRecords.submitted[id] == late && !early.contains(id)
    }
    #expect(early.contains { world.syncRecords.submitted[$0] == late && world.syncRecords.specs[$0]?.mode == .fetch })
    #expect(!laterPages.isEmpty, "seed \(seed)")
    if let maxLimit = information.maxLimit {
      for (id, spec) in laterPages {
        #expect(spec.filters.allSatisfy { ($0.limit ?? 0) <= maxLimit }, "seed \(seed): \(id) over the learned limit")
      }
    }
    #expect(world.syncRecords.submitted.count > fillAt, "seed \(seed): the gap fills paged")
    let gaps = try world.storedGaps(world.syncWindow)
    #expect(gaps.missing.isEmpty, "seed \(seed): \(gaps.missing.keys.count) authors with gaps after the fills")
  }

  // MARK: - Stalled for AUTH

  @Test(arguments: WorldStore.all, Pool.seeds)
  func aRangeStalledOnAnOpenAuthQuestionCancelsItsHeldRequests(store: WorldStore, seed: UInt64) throws {
    let table = [0: [0], 1: [1]]
    let (open, asking) = (SyncPool.relays[0], SyncPool.relays[1])
    var beforeFill: [RequestID] = []
    let world = try repeatable(seed: seed) {
      var setups = SyncPool.setups(table, relayCount: 2, seed: seed)
      // The account can sign, but the user never answers the question about this relay.
      setups[1].config.authRequiredForReads = true
      setups[1].auth = AuthContext(isOwnRelay: false, hasSigner: true)
      var world = World(seed: seed, relays: setups, signer: nil, store: try store.make())
      world.broadcast(.foreground)
      world.startSync(SyncPool.setup(table), config: SyncPool.config)
      world.run(for: .minutes(1))
      beforeFill = world.syncRecords.submitted.filter { $0.value == asking }.keys.sorted { $0.raw < $1.raw }
      // A gap fill while the question is open stalls at once on that relay and sends nothing there.
      world.syncInput(.fillGap(GapFillRequest(world.syncWindow)))
      world.run(for: .minutes(1))
      return world
    }
    let problems = try world.syncViolations()
    #expect(problems.isEmpty, "seed \(seed): \(problems)")
    #expect(world.records.askedUser.contains(asking), "seed \(seed)")
    #expect(world.sync?.statuses[asking]?.authQuestionOpen == true, "seed \(seed)")
    #expect(world.stops(asking).filter { $0 == .stalled(.auth) }.count == 2, "seed \(seed): \(world.stops(asking))")
    #expect(world.resumeResults[asking] == [.incomplete(.stalled(.auth))], "seed \(seed)")
    // Every page request the stalled resume sent (held by the session for AUTH) was cancelled.
    let pages = beforeFill.filter { world.syncRecords.specs[$0]?.mode == .fetch }
    #expect(!pages.isEmpty)
    for id in pages { #expect(world.syncRecords.cancelled.contains(id), "seed \(seed): \(id) left held") }
    let afterFill = world.syncRecords.submitted.filter { $0.value == asking }
    #expect(afterFill.count == beforeFill.count, "seed \(seed): the gap fill sent a request while AUTH was open")
    // The other relay is not held up.
    #expect(world.resumeResults[open] == [.complete], "seed \(seed)")
    let gaps = try world.storedGaps(world.syncWindow)
    #expect(gaps.missing.keys.sorted() == [SyncPool.keys[1]], "seed \(seed): the held author keeps its gap")
    #expect(gaps.listed.isEmpty)
  }

  // MARK: - Background and path down

  @Test(arguments: WorldStore.all, Pool.seeds)
  func backgroundAndPathDownStopEveryRangeAndResumeAfter(store: WorldStore, seed: UInt64) throws {
    var random = SeededRandom(seed: seed)
    let table = [0: [0], 1: [1], 2: [2], 3: [0, 2]]
    let pathDown = random.int64(in: 0...1) == 1
    let reason: PauseReason = pathDown ? .networkPathDown : .background
    var pausedAt = 0
    var duringPause = 0
    let world = try repeatable(seed: seed) {
      var world = World(
        seed: seed, relays: SyncPool.setups(table, relayCount: 3, seed: seed), signer: nil, store: try store.make())
      world.broadcast(.foreground)
      // Paused while the first pages are still in flight (the world drains its queue on every run).
      world.startSync(SyncPool.setup(table), config: SyncPool.config)
      if pathDown {
        world.syncInput(.networkPath(available: false))
        world.broadcast(.networkPath(available: false))
      } else {
        world.syncInput(.background)
        world.broadcast(.background)
      }
      pausedAt = world.syncRecords.submitted.count
      world.run(for: .minutes(5))
      duringPause = world.syncRecords.submitted.count
      #expect(world.sync?.ranges.isEmpty == true, "seed \(seed): a range kept paging while paused")
      if pathDown {
        world.broadcast(.networkPath(available: true))
        world.syncInput(.networkPath(available: true))
      } else {
        world.broadcast(.foreground)
        world.syncInput(.foreground)
      }
      world.run(for: .minutes(3))
      return world
    }
    let problems = try world.syncViolations()
    #expect(problems.isEmpty, "seed \(seed): \(problems)")
    #expect(world.syncRecords.reports.contains(.paused(reason)), "seed \(seed)")
    #expect(duringPause == pausedAt, "seed \(seed): requests sent while paused")
    for relay in world.sync?.plan.relays ?? [] {
      let results = world.resumeResults[relay] ?? []
      #expect(results.first == .incomplete(.paused(reason)), "seed \(seed): \(relay) \(results)")
      #expect(results.last == .complete, "seed \(seed): \(relay) \(results)")
    }
    let gaps = try world.storedGaps(world.syncWindow)
    #expect(gaps.missing.isEmpty, "seed \(seed): \(gaps.missing.keys.count) authors with gaps")
  }

  // MARK: - AUTH for a read-only account

  @Test(arguments: WorldStore.all, Pool.seeds)
  func relaysRequiringAuthAreCannotServeRoutesForAReadOnlyAccount(store: WorldStore, seed: UInt64) throws {
    var random = SeededRandom(seed: seed)
    // Author 2 posts only on the AUTH relay; author 1 also on an open one; author 0 only on an open one.
    let table = [0: [0], 1: [0, 1], 2: [1]]
    let authRelay = SyncPool.relays[1]
    let onConnect = random.int64(in: 0...1) == 1
    let world = try repeatable(seed: seed) {
      var setups = SyncPool.setups(table, relayCount: 2, seed: seed)
      setups[1].config.authRequiredForReads = true
      setups[1].config.challengeOnConnect = onConnect
      var world = World(seed: seed, relays: setups, signer: nil, store: try store.make())
      world.broadcast(.foreground)
      world.startSync(SyncPool.setup(table), config: SyncPool.config)
      world.run(for: .minutes(3))
      return world
    }
    let problems = try world.syncViolations()
    #expect(problems.isEmpty, "seed \(seed): \(problems)")
    let sync = try #require(world.sync)
    #expect(sync.cannotServe[authRelay] != nil, "seed \(seed)")
    #expect(world.syncRecords.reports.contains { if case .routeCannotServe(authRelay, _) = $0 { true } else { false } })
    #expect(world.records.askedUser.isEmpty && world.records.authenticated.isEmpty, "seed \(seed)")
    #expect(!world.records.log.contains { $0.contains("> [\"AUTH\"") }, "seed \(seed): an AUTH was sent")
    #expect(sync.plan.unrouted == [SyncPool.keys[2]: .cannotServe], "seed \(seed): \(sync.plan.unrouted)")
    #expect(sync.plan.relaysByAuthor[SyncPool.keys[1]] == [SyncPool.relays[0]], "seed \(seed)")
    // The author every route of which cannot serve is listed, not shown as a gap; the others have none.
    let gaps = try world.storedGaps(world.syncWindow)
    #expect(gaps.listed == [SyncPool.keys[2]: .cannotServe], "seed \(seed)")
    #expect(gaps.missing.isEmpty, "seed \(seed): \(gaps.missing.keys.count) authors with gaps")
  }

  // MARK: - Subscription slots

  /// Every relay of the plan resumed, nothing pages any more, every relay has its live stream, and retention ran.
  static func everyRelaySynced(_ world: World, seed: UInt64) throws {
    let problems = try world.syncViolations()
    #expect(problems.isEmpty, "seed \(seed): \(problems)")
    let sync = try #require(world.sync)
    #expect(sync.ranges.isEmpty, "seed \(seed): ranges left paging")
    for relay in sync.plan.relays {
      #expect(world.resumeResults[relay]?.isEmpty == false, "seed \(seed): \(relay) never resumed")
      #expect(sync.relays[relay]?.live != nil, "seed \(seed): \(relay) has no live stream")
    }
    #expect(world.syncRecords.retentionRuns == 1, "seed \(seed): retention never ran")
    #expect(world.records.log.contains { $0.contains(" < [\"EVENT\"") }, "seed \(seed)")
  }

  @Test(arguments: WorldStore.all, Pool.seeds)
  func oneSlotRelaysPageBeforeTheirLiveStreamAndRetentionRuns(store: WorldStore, seed: UInt64) throws {
    // Four relays allow one subscription, the fifth ten.
    let table = [0: [0], 1: [1], 2: [2], 3: [3], 4: [4], 5: [0, 4]]
    let world = try repeatable(seed: seed) {
      let setups = SyncPool.setups(table, relayCount: 5, seed: seed) { index, config in
        config.maxSubscriptions = index < 4 ? 1 : 10
      }
      var world = World(seed: seed, relays: setups, signer: nil, store: try store.make())
      world.broadcast(.foreground)
      world.startSync(SyncPool.setup(table), config: SyncPool.config)
      world.syncInput(.requestRetention)
      world.run(for: .minutes(60))
      return world
    }
    try Self.everyRelaySynced(world, seed: seed)
    let gaps = try world.storedGaps(world.syncWindow)
    #expect(gaps.missing.isEmpty, "seed \(seed): \(gaps.missing.keys.count) authors with gaps")
  }

  @Test(arguments: WorldStore.all, Pool.seeds)
  func aLiveFilterChunkedIntoEverySlotWaitsForThePages(store: WorldStore, seed: UInt64) throws {
    // Four authors on a relay with three slots and short messages: the live filter alone needs every slot.
    let table = [0: [0], 1: [0], 2: [0], 3: [0], 4: [1]]
    let world = try repeatable(seed: seed) {
      let setups = SyncPool.setups(table, relayCount: 2, seed: seed) { index, config in
        config.maxSubscriptions = 3
        if index == 0 { config.maxMessageLength = 180 }
      }
      var world = World(seed: seed, relays: setups, signer: nil, store: try store.make())
      world.broadcast(.foreground)
      world.startSync(SyncPool.setup(table), config: SyncPool.config)
      world.syncInput(.requestRetention)
      world.run(for: .minutes(60))
      return world
    }
    try Self.everyRelaySynced(world, seed: seed)
    let gaps = try world.storedGaps(world.syncWindow)
    #expect(gaps.missing.isEmpty, "seed \(seed): \(gaps.missing.keys.count) authors with gaps")
  }
}
