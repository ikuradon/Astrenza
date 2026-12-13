import AstrenzaCore
import FakeRelay
import NostrKit
import NostrTestSupport
import RelayCore
import RelayWorld
import StoreCore
import SyncCore
import Testing

/// By-id lookups beside the home sync in the world loop (decision 0002, "Resolvers", by-id reads), seeds 1-20: a
/// repost's target that only its hint relay holds is stored, nothing is recorded for the lookup, and the home sync
/// plans, resumes and stores as it does without the lookup.
struct NoteLookupScenarioTests {
  static let stranger = TestSigner(label: "world-note-stranger")
  static let hint = RelayURL("wss://note-hint.example")
  static let target = stranger.sign(createdAt: World.epoch - 90_000, kind: 1, content: "a reposted note")
  static let table: [Int: [Int]] = [0: [0], 1: [1], 2: [2, 3]]

  static func run(seed: UInt64, lookup: Bool) throws -> World {
    var hintConfig = FakeRelayConfig(url: hint)
    hintConfig.maxSubscriptions = 2
    let setups =
      SyncPool.setups(table, relayCount: 4, seed: seed)
      + [WorldRelaySetup(config: hintConfig, events: [target], policy: .lazy, auth: SyncPool.readOnly)]
    var world = World(seed: seed, relays: setups, signer: nil, store: InMemoryStore())
    world.broadcast(.foreground)
    world.startSync(SyncPool.setup(table), config: SyncPool.config)
    world.run(for: .seconds(30))
    if lookup {
      let repost = SyncPool.authors[0].sign(
        createdAt: World.epoch - 60, kind: 6,
        tags: [["e", target.id.hex, hint.string], ["p", stranger.publicKey.hex]],
        content: "")
      let parsed = try #require(Repost(event: repost))
      let reference = try #require(parsed.target)
      let hints = NoteHints(
        explicit: reference.relay.map { [$0] } ?? [], author: parsed.targetAuthor, referencing: [repost.id])
      world.lookUpNotes([reference.id], hints: [reference.id: hints], context: IdPlanner.Context())
    }
    world.run(for: .seconds(60))
    return world
  }

  @Test(arguments: Pool.seeds)
  func aRepostTargetOnlyOnItsHintRelayIsStoredBesideAnUnchangedHomeSync(seed: UInt64) throws {
    let world = try repeatable(seed: seed) { try Self.run(seed: seed, lookup: true) }
    let alone = try Self.run(seed: seed, lookup: false)
    #expect(Array(world.notes.results.values) == [NoteLookupResult(found: [Self.target.id])], "seed \(seed)")
    #expect(try world.store.event(id: Self.target.id) != nil)
    #expect(Set(world.notes.requests.values) == [Self.hint], "seed \(seed)")
    // Nothing is recorded for a request by id, and the sync machine never saw one.
    #expect(try world.store.filterShapes(relay: Self.hint, account: World.account).isEmpty, "seed \(seed)")
    #expect(world.syncRecords.submitted.keys.allSatisfy { !NoteLookups.isLookup($0) })
    #expect(world.syncRecords.recorded.allSatisfy { $0.relay != Self.hint && $0.shape.ids == nil })
    // The home sync is the same as without the lookup.
    let problems = try world.syncViolations()
    #expect(problems.isEmpty, "seed \(seed): \(problems)")
    #expect(world.sync?.plan == alone.sync?.plan, "seed \(seed)")
    #expect(world.resumeResults == alone.resumeResults, "seed \(seed)")
    let home = Filter(authors: SyncPool.keys, kinds: [1])
    #expect(
      Set(try world.store.events(matching: home).map(\.id)) == Set(try alone.store.events(matching: home).map(\.id)),
      "seed \(seed)")
    #expect(try world.storedGaps(world.syncWindow).missing == alone.storedGaps(alone.syncWindow).missing)
  }
}
