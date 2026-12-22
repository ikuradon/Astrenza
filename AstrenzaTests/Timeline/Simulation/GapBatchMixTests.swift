import HomeTimeline
import NostrKit
import ResolverCore
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// A home list with one gap row for the simulation's batch mixes: posts by one author, each with a link whose read page
/// grows its row (a declared, measured height change), the gap between them, and a load of the gap running so that its
/// posts fill it as soon as they arrive.
@MainActor
final class GapBatchFixture {
  typealias Fix = HomeFixtures
  static let alice = Fix.key(1)
  static let bob = Fix.key(2)
  /// The missing range: between the newer posts (3000 down to 2890) and the older ones (2000 down to 1890).
  static let missing: ClosedRange<Int64> = 2_001...2_880
  static let page: [Event] =
    (0..<12).map { post(3_000 - 10 * Int64($0)) } + (0..<12).map { post(2_000 - 10 * Int64($0)) }

  static func link(_ second: Int64) -> String { "https://example.com/\(second)" }
  /// Two lines, so the row is taller than the height cache's estimate: a new post that takes the estimate (it lands off
  /// screen) never brings just the height a deleted one takes away.
  private static func post(_ second: Int64) -> Event { Fix.event(alice, second, content: "note\n\(link(second))") }

  let source: HomeTimelineSource
  let sim: ContainerSimulation
  let gap = HomeGap.rowID(lowerBound: missing.lowerBound)

  init(mutant: CollectionTimelineMutant?) {
    source = HomeTimelineSource(authors: [Self.alice, Self.bob])
    source.gapLoadRequested = { _, _, _ in }
    source.showGaps([Self.missing])
    source.start(Self.page, cut: false)
    source.tick(now: 1)
    sim = ContainerSimulation(home: source, mutant: mutant)
    sim.beginSetup("load the gap")
    source.loadGap(gap)
    sim.idle(2)
  }

  /// The row `distance` rows below the gap row (above it when negative), from the live list.
  func row(_ distance: Int) -> TimelineRowID? {
    guard let index = source.index(of: gap), source.rowIDs.indices.contains(index + distance) else { return nil }
    return source.rowIDs[index + distance]
  }

  /// The post shown by row `id`.
  func post(_ id: TimelineRowID) -> Event? { Self.page.first { HomeTimelineSource.rowID($0.id) == id } }

  /// Scrolls (unmeasured) until row `id`'s top is `offset` from the ruler, then lets the list settle.
  func place(_ id: TimelineRowID, at offset: CGFloat) {
    sim.beginSetup("place")
    for _ in 0..<20 {
      guard let now = sim.offset(of: id) else { return }
      let delta = now - offset
      if abs(delta) < 0.001 { break }
      sim.step(scroll: delta)
    }
    sim.idle(2)
  }

  func height(_ id: TimelineRowID) -> CGFloat? {
    sim.controller.indexByID[id].flatMap { $0 < sim.controller.layout.count ? sim.controller.layout.heights[$0] : nil }
  }

  /// What the source receives for each change: a new post above every shown one, two posts of the missing range, the
  /// deletion of a post, and the read page of a post's link.
  static let topPost = Fix.event(bob, 3_200)
  static let fill = [Fix.event(bob, 2_500), Fix.event(bob, 2_400)]
  static func deletion(of posts: [Event]) -> Event { Fix.deletion(alice, 3_100, of: posts.map(\.id)) }
  static func page(of post: Event) -> ResolveResult {
    .preview(
      link(post.createdAt),
      LinkPreview(
        title: "Read page", description: nil, image: "https://example.com/picture.png",
        imageSize: PictureSize(width: 1_200, height: 630)))
  }
}

@MainActor
@Suite(.serialized)
struct GapBatchMixTests {
  /// One drag frame takes the growing post (two rows above the gap) and most of the post below it past the ruler, so
  /// that the gap row is R6's pick of the layout the batch meets; that batch also fills the gap, removes the post
  /// directly above it and brings a new top post. The container keeps the nearest row above the gap that the batch
  /// keeps, the growing post itself, where it was, and compensates the top post. The check judges that post there,
  /// and catches the `uncompensated` mutant, which leaves the top post's height in the post's place.
  @Test(arguments: [nil, CollectionTimelineMutant.uncompensated])
  func theGrowingPostKeptAboveAFilledGapWhosePostAboveTheBatchRemoves(mutant: CollectionTimelineMutant?) throws {
    let fixture = GapBatchFixture(mutant: mutant)
    let sim = fixture.sim
    defer { sim.tearDown() }
    let source = fixture.source
    let removed = try #require(fixture.row(-1))
    let growing = try #require(fixture.row(-2))
    let removedPost = try #require(fixture.post(removed))
    let growingPost = try #require(fixture.post(growing))
    fixture.place(growing, at: -10)
    sim.momentum.isTracking = true
    sim.begin("grow, fill, remove and insert while dragging past", moving: true)
    #expect(sim.pinnedRow == growing, "\(sim.state())")
    let growingHeight = try #require(fixture.height(growing))
    let removedHeight = try #require(fixture.height(removed))
    let offset = try #require(sim.offset(of: growing))
    // Past the growing post and 60 % of the one below it: R6 names the gap row.
    let scroll = (offset + growingHeight + 0.6 * removedHeight).rounded()
    sim.step(scroll: scroll, userAction: true) {
      source.receive([GapBatchFixture.deletion(of: [removedPost]), GapBatchFixture.topPost] + GapBatchFixture.fill)
      source.receive(resolved: [GapBatchFixture.page(of: growingPost)])
      source.showWaitingChanges()
    }
    let top = HomeTimelineSource.rowID(GapBatchFixture.topPost.id)
    #expect(
      sim.frameBatches.contains {
        $0.filledGaps.contains(fixture.gap) && $0.removedIDs.contains(removed) && $0.insertedIDs.contains(top)
          && $0.heightChanges.keys.contains(growing)
      }, "\(sim.state())")
    let grown = try #require(fixture.height(growing))
    #expect(abs(grown - growingHeight) > 1, "the post's height did not change: \(sim.state())")
    if mutant == nil {
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
      #expect(sim.judgedRow == growing, "\(sim.state())")
      let after = try #require(sim.offset(of: growing))
      #expect(abs(after - (offset - scroll)) < 1e-6, "\(after) \(sim.state())")
    } else {
      #expect(
        sim.violations.contains { $0.kind == .anchorMoved && $0.detail.hasPrefix("\(growing.rawValue) off by") },
        "\(sim.violations.map(\.description))")
    }
  }
  /// The gap row R6's pick 10 pt below the ruler, then one batch (the pill's tap) that fills the gap with two posts,
  /// deletes every post above it and brings a new top post. The rows left are still taller than the screen, and the
  /// container keeps the gap row 10 pt below the ruler while it measures the new rows right after the batch. The
  /// `staleContentSize` mutant (the layout's size report taken from `contentSize`, which still reads the height before
  /// the batch) clamps the offset to the top and moves the gap row.
  @Test(arguments: [nil, CollectionTimelineMutant.staleContentSize])
  func aGapLoadThatDeletesEveryPostAboveTheGapKeepsThePostBeingRead(mutant: CollectionTimelineMutant?) throws {
    let fixture = GapBatchFixture(mutant: mutant)
    let sim = fixture.sim
    defer { sim.tearDown() }
    fixture.place(fixture.gap, at: 10)
    sim.begin("delete every post above the gap", moving: false)
    #expect(sim.pinnedRow == fixture.gap, "\(sim.state())")
    let upper = Array(GapBatchFixture.page.prefix(12))
    sim.step(userAction: true) {
      fixture.source.receive(
        [GapBatchFixture.deletion(of: upper), GapBatchFixture.topPost] + GapBatchFixture.fill)
      fixture.source.showWaitingChanges()
    }
    let top = HomeTimelineSource.rowID(GapBatchFixture.topPost.id)
    #expect(
      sim.frameBatches.contains {
        $0.removedIDs.count == upper.count && $0.insertedIDs.contains(top) && $0.filledGaps.contains(fixture.gap)
      }, "\(sim.state())")
    #expect(sim.judgedRow == fixture.gap, "\(sim.state())")
    if mutant == nil {
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
      #expect(sim.offset(of: fixture.gap).map { abs($0 - 10) < 1e-6 } == true, "\(sim.state())")
      let layout = sim.controller.layout
      #expect(abs(sim.collectionView.contentSize.height - layout.top(of: layout.count)) < 1e-6, "\(sim.state())")
      sim.idle(3)
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
      #expect(sim.offset(of: fixture.gap).map { abs($0 - 10) < 1e-6 } == true, "\(sim.state())")
    } else {
      #expect(
        sim.violations.contains { $0.kind == .anchorMoved && $0.detail.hasPrefix("\(fixture.gap.rawValue) off by") },
        "\(sim.violations.map(\.description))")
    }
  }

  /// A gap fill with a top insert, the gap row R6's pick 10 pt below the ruler, at rest or in a drag frame: the
  /// container keeps the post above the gap, 10 pt into the screen, and the check measures it. When the list loses that
  /// post after the batch (a test observer gives its row another identity in the container's row order and index,
  /// with no removal reported), the check reports the row kept lost, as for any anchored row gone from the list, and
  /// does not pass the frame unjudged.
  @Test(arguments: [(false, false), (false, true), (true, false), (true, true)])
  func aKeptRowTheListLosesIsReportedLost(moving: Bool, lost: Bool) throws {
    let fixture = GapBatchFixture(mutant: nil)
    let sim = fixture.sim
    defer { sim.tearDown() }
    let source = fixture.source
    let gap = fixture.gap
    let above = try #require(fixture.row(-1))
    fixture.place(gap, at: 10)
    if lost {
      _ = source.addApplyObserver { [weak controller = sim.controller] batch in
        guard batch.filledGaps.contains(gap), let controller, let index = controller.indexByID[above] else { return }
        let renamed = TimelineRowID("renamed-\(above.rawValue)")
        controller.ids[index] = renamed
        controller.indexByID[above] = nil
        controller.indexByID[renamed] = index
      }
    }
    sim.momentum.isTracking = moving
    sim.begin("gap fill, the row kept \(lost ? "lost" : "kept")", moving: moving)
    #expect(sim.pinnedRow == gap, "\(sim.state())")
    sim.step(scroll: moving ? 1 : 0, userAction: true) {
      source.receive([GapBatchFixture.topPost] + GapBatchFixture.fill)
      source.showWaitingChanges()
    }
    let top = HomeTimelineSource.rowID(GapBatchFixture.topPost.id)
    #expect(
      sim.frameBatches.contains { $0.filledGaps.contains(gap) && $0.insertedIDs.contains(top) }, "\(sim.state())")
    if lost {
      #expect(sim.controller.indexByID[above] == nil, "the observer did not take the row from the list")
      #expect(
        sim.violations.contains {
          $0.frame == sim.frame && $0.kind == .anchorLost && $0.detail.hasPrefix(above.rawValue)
        }, "\(sim.violations.map(\.description))")
    } else {
      #expect(sim.violations.isEmpty, "\(sim.violations.map(\.description))")
      #expect(sim.judgedRow == above, "\(sim.state())")
    }
  }

  /// The mutants the mixes run, each where its rule can move the row kept (`exposes`).
  static let mutants: [CollectionTimelineMutant] = [.uncompensated, .partial, .survivorStays, .wrongPick, .gapRowHeld]

  /// Every meaningful mix of five changes in one batch (`BatchMix.all`), with the gap above R, at R or below it on
  /// screen, at rest, in a drag frame, in a drag frame that takes the growing post past the ruler, in one that takes
  /// the post past the ruler as the batch deletes it, and in the batch that releases a momentum's hold. On the real
  /// container the check finds no violation, measures the row the rules keep in the batch's frame, and never leaves
  /// that frame unjudged; every mutant a mix can expose moves that row there. Each motion catches every mutant at least
  /// once.
  @Test(arguments: BatchMix.Motion.allCases)
  func everyMixInOneBatchKeepsTheRowTheRulesKeep(_ motion: BatchMix.Motion) {
    var failures: [String] = []
    var caught: [String: Int] = [:]
    let mixes = BatchMix.all.filter { $0.motion == motion }
    for mix in mixes {
      let healthy = BatchMixRun.run(mix, mutant: nil)
      failures += healthy.problems.map { "\(mix): \($0)" }
      if !healthy.violations.isEmpty { failures.append("\(mix): \(healthy.violations[0].description)") }
      if healthy.kept == nil || healthy.judged != healthy.kept {
        failures.append(
          "\(mix): judged \(healthy.judged?.rawValue ?? "none"), kept \(healthy.kept?.rawValue ?? "none")")
      }
      for mutant in Self.mutants where Self.exposes(mutant, mix) {
        let run = BatchMixRun.run(mix, mutant: mutant)
        failures += run.problems.map { "\(mix) \(mutant.rawValue): \($0)" }
        if run.caughtOnKeptRow {
          caught[mutant.rawValue, default: 0] += 1
        } else {
          failures.append("\(mix): \(mutant.rawValue) passed, \(run.violations.prefix(1).map(\.description))")
        }
      }
    }
    print("batch mixes \(motion.rawValue): \(mixes.count) mixes, caught \(caught.sorted { $0.key < $1.key })")
    #expect(failures.isEmpty, "\(failures.count) failures: \(failures.prefix(6))")
    #expect(Self.mutants.allSatisfy { (caught[$0.rawValue] ?? 0) > 0 }, "\(caught)")
  }

  /// The mixes hold every subset of the five changes, each in every place and motion where its parts mean something
  /// together.
  @Test func theMixesHoldEverySubsetOfTheChanges() {
    let subsets = Set(BatchMix.all.map { $0.changes.map(\.rawValue) })
    #expect(subsets.count == 1 << BatchMix.Change.allCases.count)
    #expect(BatchMix.all.count == 248)
    for motion in [BatchMix.Motion.rest, .drag, .momentum] {
      for place in [BatchMix.Place.above, .below] {
        #expect(BatchMix.all.filter { $0.place == place && $0.motion == motion }.count == 24)
      }
      #expect(BatchMix.all.filter { $0.place == .anchor && $0.motion == motion }.count == 8)
    }
    #expect(BatchMix.all.filter { $0.motion == .dragPast }.count == 16 + 16 + 8)
    #expect(BatchMix.all.filter { $0.motion == .dragPastRemoval }.count == 16 + 16 + 8)
  }

  /// Whether `mutant` moves the row kept in `mix` (the table each mutant was run against in full; it moves that row in
  /// these mixes and in no other).
  /// - `uncompensated` moves no row: in every mix that changes height above the row kept (`needsCompensation`).
  /// - `partial` compensates 90 %: the same mixes; run where the batch also carries the growth or the deletion of the
  ///   post the drag took past the ruler.
  /// - `survivorStays` leaves the row below a removed R where it was: in every mix that removes R.
  /// - `gapRowHeld` keeps a filled gap row instead of the row above it: with the gap as R and the fill.
  /// - `wrongPick` compensates against the row two below R's, which keeps its place by the same rules: when R is
  ///   removed; with the gap above R, when R grows at rest, in a drag or a momentum (it pushes the row two below down);
  ///   with the gap as R, with the fill (the rows the fill brings push the row above the gap up); with the gap below R
  ///   (the gap row two below it), when R grows, unless the fill and the removal above the gap make R the row kept
  ///   above the gap, and when the post above the gap is removed without the fill.
  static func exposes(_ mutant: CollectionTimelineMutant, _ mix: BatchMix) -> Bool {
    let growsR = mix.has(.growth) && mix.motion != .dragPast
    switch mutant {
    case .uncompensated: return needsCompensation(mix)
    case .partial: return (mix.has(.growth) || mix.motion == .dragPastRemoval) && needsCompensation(mix)
    case .survivorStays: return mix.has(.anchorRemoval)
    case .gapRowHeld: return mix.place == .anchor && mix.has(.gapFill)
    case .wrongPick:
      if mix.has(.anchorRemoval) { return true }
      let fill = mix.has(.gapFill)
      let aboveGap = mix.has(.aboveGapRemoval)
      switch mix.place {
      case .above: return growsR
      case .anchor: return fill
      case .below: return (growsR && !(aboveGap && fill)) || (aboveGap && !fill)
      }
    default: return false
    }
  }

  /// Whether the batch changes the height above the row kept, so that the container moves the content: a top insert;
  /// with the gap above R, the fill or the removal above the gap; with the gap as R, the removal above it without the
  /// fill (with the fill the row kept is above it); with the gap below R, the fill with both removals (the gap row then
  /// takes R's place and the fill lands above it); and the growing or deleted post when the drag takes it past the
  /// ruler, unless the fill and the removal above the gap make that post (when it is deleted, the row above it) the row
  /// kept.
  static func needsCompensation(_ mix: BatchMix) -> Bool {
    if mix.has(.topInsert) { return true }
    let past = mix.passesThePin
    let fill = mix.has(.gapFill)
    let aboveGap = mix.has(.aboveGapRemoval)
    switch mix.place {
    case .above: return fill || aboveGap || past
    case .anchor: return (aboveGap && !fill) || (past && !(aboveGap && fill))
    case .below: return (fill && aboveGap && mix.has(.anchorRemoval)) || past
    }
  }
}
