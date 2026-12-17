import AstrenzaCore
import DebugTimelineWorld
import HomeTimeline
import NostrKit
import RelayWorld
import StoreCore
import SyncCore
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
    0x46B6_9C99_F600_D79D, 0xD621_480B_DE7E_196D, 0x3348_BC7F_2789_D272, 0x2E16_6946_11EF_C939, 0x8A8D_B951_D4D0_55F1,
    0x63DF_F2A4_AFBE_86C8,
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
    // Media of every form: a single picture without `dim` (its box learns its size), and grids.
    let pictures = posts.map { post in post.tags.filter { $0.name == "imeta" } }
    #expect(
      pictures.contains { $0.count == 1 && !$0[0].fields.contains { $0.hasPrefix("dim ") } },
      "seed \(seed): no single picture without dim")
    #expect(pictures.contains { $0.count > 1 }, "seed \(seed): no grid")
    // The stranger's quoted and reposted notes are held by no relay and no earlier session: only a lookup stores them.
    let held = Set((posts + plan.preloaded).map(\.id))
    #expect(plan.lookedUp.allSatisfy { !held.contains($0.id) && (try? home.store.event(id: $0.id)) == nil })
    func quoted(_ note: Event) -> Bool {
      posts.contains { $0.kind == 1 && $0.tags.contains { $0.name == "q" && $0.value == note.id.hex } }
    }
    func reposted(_ note: Event) -> Bool {
      posts.contains { $0.kind == 6 && $0.tags.contains { $0.name == "e" && $0.value == note.id.hex } }
    }
    #expect(plan.lookedUp.contains(where: quoted), "seed \(seed): no quote of a note only a lookup stores")
    #expect(plan.lookedUp.contains(where: reposted), "seed \(seed): no repost of a note only a lookup stores")
    #expect(plan.lookedUp.allSatisfy { quoted($0) || reposted($0) })
    // The first of them a quote quotes is under a content warning: its card covers it until a tap reveals it.
    let quotedNotes = plan.lookedUp.filter(quoted)
    #expect(
      quotedNotes.first?.tags.contains { $0.name == "content-warning" } == true,
      "seed \(seed): the first looked-up quoted note has no content warning")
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
    #expect(target.map { materializer.post($0.id) != nil && !materializer.isRemoved($0.id) } == true, "seed \(seed)")
    #expect(Set(produced.inserted).count == produced.inserted.count, "seed \(seed): an event inserted twice")
  }

  /// Across the seeds, the stranger's quoted notes take each form a quote card draws differently: under a content
  /// warning, with a single picture without `imeta dim`, and longer than the six lines the card shows.
  @Test func theQuotedNotesTakeEveryForm() {
    let notes = Self.seeds.flatMap { seed in
      let plan = HomeWorldPlan(seed: seed)
      let quoting = plan.history.values.flatMap { $0 }.filter { $0.kind == 1 }
      return plan.lookedUp.filter { note in
        quoting.contains { $0.tags.contains { $0.name == "q" && $0.value == note.id.hex } }
      }
    }
    #expect(notes.contains { $0.tags.contains { $0.name == "content-warning" } }, "no quoted note under a warning")
    #expect(
      notes.contains { note in
        let pictures = note.tags.filter { $0.name == "imeta" }
        return pictures.count == 1 && !pictures[0].fields.contains { $0.hasPrefix("dim ") }
      }, "no quoted note with a single picture without dim")
    #expect(notes.contains { $0.content.split(separator: "\n").count > 6 }, "no quoted note of more than six lines")
  }

  @Test func aSeedRunsTheSameTwice() throws {
    let first = try Self.run(3).produced
    let second = try Self.run(3).produced
    #expect(first == second)
  }

  /// Relay B's outage leaves a gap row in the middle of the timeline (below the posts made since, above the history)
  /// and the oldest hour a gap row below the history; a fill of the middle one loads one page from its newer side.
  @Test(arguments: seeds)
  func theOutageLeavesAGapInTheMiddleThatAFillLoads(seed: UInt64) throws {
    var home = HomeWorld(plan: HomeWorldPlan(seed: seed))
    home.start()
    _ = home.advance(to: HomeWorldPlan.duration)
    let gaps = home.gaps
    #expect(gaps.count == 2, "seed \(seed): \(gaps)")
    let (bottom, middle) = (try #require(gaps.first), try #require(gaps.last))
    #expect(bottom.lowerBound == World.epoch - HomeWorld.config.initialWindow, "seed \(seed)")
    #expect(middle.lowerBound > World.epoch && middle.upperBound < World.epoch + HomeWorldPlan.duration / 1000)
    let stops = home.gapStops.count
    home.fillGap(middle)
    #expect(home.isFillingGap)
    let loaded = home.advance(to: HomeWorldPlan.duration + 3_000)
    #expect(!home.isFillingGap)
    #expect(home.gapStops.stops(since: stops).allSatisfy { $0 == .stalled(.pageBudget) })
    #expect(!loaded.isEmpty && loaded.allSatisfy { middle.contains($0.createdAt) }, "seed \(seed)")
    let after = home.gaps
    #expect(after.count <= 2 && after.first == bottom, "seed \(seed): \(after)")
    if after.count == 2 { #expect(after[1].lowerBound == middle.lowerBound && after[1].upperBound < middle.upperBound) }
    // The bottom gap loads too: it closes, or what is left of it ends lower.
    home.fillGap(bottom)
    _ = home.advance(to: HomeWorldPlan.duration + 6_000)
    let left = home.gaps.first { $0.lowerBound == bottom.lowerBound }
    #expect(left.map { $0.upperBound < bottom.upperBound } ?? true, "seed \(seed): \(home.gaps)")
  }
}
