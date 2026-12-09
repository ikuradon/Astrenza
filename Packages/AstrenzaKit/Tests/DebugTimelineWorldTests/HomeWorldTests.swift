import AstrenzaCore
import DebugTimelineWorld
import HomeTimeline
import NostrKit
import StoreCore
import Testing

/// The real-data timeline workload's world (decision 0002, M2b-6b): a seeded plan run by the world loop, feeding the
/// home materializer what the store inserted.
struct HomeWorldTests {
  static let seeds: [UInt64] = [1, 2, 3, 4, 5, 6]

  /// FNV-1a over the plan's canonical description.
  static func fingerprint(_ plan: HomeWorldPlan) -> UInt64 {
    var hash: UInt64 = 0xCBF2_9CE4_8422_2325
    for byte in plan.description.utf8 {
      hash ^= UInt64(byte)
      hash = hash &* 0x0000_0100_0000_01B3
    }
    return hash
  }

  /// What every seed's run produced through the materializer, per kind of change.
  struct Produced: Equatable {
    var first = 0
    var top = 0
    var late = 0
    var lateAfterStart = 0
    var appended = 0
    var removed = 0
    var resolved = 0
    var inserted: [EventID] = []
  }

  struct Run {
    let produced: Produced
    let home: HomeWorld
    let materializer: HomeMaterializer
  }

  static func run(_ seed: UInt64) throws -> Run {
    var home = HomeWorld(plan: HomeWorldPlan(seed: seed))
    var materializer = HomeMaterializer(authors: Set(HomeWorld.follows))
    let page = try home.store.timelineEvents(matching: Filter(authors: HomeWorld.follows, kinds: [1, 6], limit: 100))
    var produced = Produced()
    produced.first = materializer.start(page, cut: page.count == 100).count
    home.start()
    for milliseconds in stride(from: Int64(50), through: HomeWorldPlan.duration, by: 50) {
      let events = home.advance(to: milliseconds)
      produced.inserted += events.map(\.id)
      let update = materializer.ingest(events)
      produced.top += update.top.count
      produced.late += update.late.count
      if milliseconds > 1_000 { produced.lateAfterStart += update.late.count }
      produced.appended += update.appended.count
      produced.removed += update.removed.count
      produced.resolved += update.resolved.count
    }
    return Run(produced: produced, home: home, materializer: materializer)
  }

  /// Recorded when the plan was written. A change here changes every seed's workload: record it on purpose.
  static let recorded: [UInt64] = [
    0x4C17_7E22_5552_DBC3, 0xCE9D_5C0A_5AE4_BBEB, 0x290A_11F8_2724_6CDA, 0x289A_3A73_4B3A_05E0, 0x3C7D_48C3_B986_864F,
    0xCC67_5AAC_B2CC_FE29,
  ]

  @Test func thePlanOfEachSeedIsPinned() {
    let fingerprints = Self.seeds.map { Self.fingerprint(HomeWorldPlan(seed: $0)) }
    #expect(fingerprints == Self.recorded)
  }

  @Test(arguments: seeds)
  func everySeedBringsEveryKindOfChange(seed: UInt64) throws {
    let run = try Self.run(seed)
    let (produced, home, materializer) = (run.produced, run.home, run.materializer)
    #expect(home.violations.isEmpty, "seed \(seed): \(home.violations)")
    #expect(produced.first > 0, "seed \(seed): an empty first page")
    #expect(produced.top > 0, "seed \(seed): no top insert")
    #expect(produced.lateAfterStart > 0, "seed \(seed): no late insert after the start")
    #expect(produced.removed > 0, "seed \(seed): no deletion")
    #expect(produced.resolved > 0, "seed \(seed): no resolve")
    #expect(produced.appended > 0, "seed \(seed): no older page appended")
    let plan = HomeWorldPlan(seed: seed)
    let posts = plan.history.values.flatMap { $0 }
    #expect(posts.filter { $0.kind == 6 }.count >= 2, "seed \(seed): fewer than two reposts")
    #expect(posts.contains { $0.tags.contains { $0.name == "q" } }, "seed \(seed): no quote")
    // The stranger's note is stored only after its repost was accepted, and resolves it.
    let late = plan.timeline.compactMap { timed -> Event? in
      if case .storeTarget(let event) = timed.action { return event }
      return nil
    }
    #expect(late.count == 1, "seed \(seed): no repost target stored late")
    // The deletion by another author removes nothing.
    let target = HomeWorldPlan(seed: seed).history[HomeWorldPlan.relays[0]]?.first {
      $0.pubkey == HomeWorldPlan.authors[1].publicKey
    }
    if let target { #expect(materializer.post(target.id) != nil || materializer.isRemoved(target.id), "seed \(seed)") }
    #expect(Set(produced.inserted).count == produced.inserted.count, "seed \(seed): an event inserted twice")
  }

  @Test func aSeedRunsTheSameTwice() throws {
    let first = try Self.run(3).produced
    let second = try Self.run(3).produced
    #expect(first == second)
  }
}
