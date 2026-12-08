#if canImport(Store)
  import NostrKit
  import RelayCore
  import RelayWorld
  import Store
  import StoreCore
  import Testing

  /// The world loop with the GRDB store on an in-memory database (macOS only, decision 0002 harness rules): the same
  /// seed gives the same message log as with the in-memory store, and both stores end up holding the same events,
  /// relay records, filter shapes and coverage.
  struct StoreEquivalenceScenarioTests {
    static func run(seed: UInt64, store: any SyncStore) -> World {
      var world = ScenarioTests.mixedWorld(seed: seed, store: store)
      Workload(counts: true).run(&world, seed: seed)
      for relay in world.relays {
        world.startPager(relay: relay, filter: Pool.notesFilter, until: Pool.newest + 10, pageLimit: 5)
      }
      world.run(for: .minutes(10))
      return world
    }

    /// One test over the seeds, so that coverage is shown to be compared: some seeds' pagers stall before completing.
    @Test func theGRDBStoreRunsTheSameWorldAsTheInMemoryStore() throws {
      var seedsWithCoverage = 0
      for seed in Pool.seeds {
        seedsWithCoverage += try compare(seed: seed) ? 1 : 0
      }
      #expect(seedsWithCoverage >= 10, "only \(seedsWithCoverage) seeds completed a range")
    }

    /// Compares one seed's runs; true when ranges were completed (and their coverage compared).
    func compare(seed: UInt64) throws -> Bool {
      let memory = Self.run(seed: seed, store: InMemoryStore())
      let grdb = Self.run(seed: seed, store: try GRDBStore())
      #expect(memory.records.violations.isEmpty && grdb.records.violations.isEmpty, "seed \(seed)")
      #expect(grdb.records.logText == memory.records.logText, "seed \(seed): logs differ")
      let stored = try grdb.store.events(matching: Filter())
      #expect(stored == (try memory.store.events(matching: Filter())), "seed \(seed): stored events differ")
      #expect(stored.count > 20, "seed \(seed): the run stored events")
      for event in Pool.notes {
        #expect(try grdb.store.relays(seen: event.id) == memory.store.relays(seen: event.id), "seed \(seed)")
      }
      for relay in memory.relays {
        let shapes = try memory.store.filterShapes(relay: relay, account: World.account)
        #expect(try grdb.store.filterShapes(relay: relay, account: World.account) == shapes, "seed \(seed) \(relay)")
        for shape in shapes.union(memory.records.completed.map(\.shape)) {
          let expected = try memory.store.completedIntervals(relay: relay, shape: shape, account: World.account)
          let actual = try grdb.store.completedIntervals(relay: relay, shape: shape, account: World.account)
          #expect(actual == expected, "seed \(seed) \(relay) \(shape)")
        }
      }
      return !memory.records.completed.isEmpty
    }
  }
#endif
