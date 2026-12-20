import HomeTimeline
import NostrKit
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// The anchored gap row's rule in the container (decision 0002, UX-3 "Gap load"). The source's gap rows and their loads
/// are the package's `HomeGapTests`.
@MainActor
struct HomeGapTests {
  typealias Fix = HomeFixtures
  let alice = Fix.key(1)
  let bob = Fix.key(2)
  /// The missing range: between the newer posts (3000 down to 2610) and the older ones (1000 down to 810).
  let gap: ClosedRange<Int64> = 1_001...2_600
  var gapID: TimelineRowID { HomeGap.rowID(lowerBound: gap.lowerBound) }

  private var page: [Event] {
    (0..<40).map { Fix.event(alice, 3_000 - 10 * Int64($0)) }
      + (0..<20).map { Fix.event(alice, 1_000 - 10 * Int64($0)) }
  }

  /// A source given the first page, with `gaps` known before it applies; `hold` set after the first tick.
  private func start(
    gaps: [ClosedRange<Int64>], hold: FakeHold? = nil
  ) -> (HomeTimelineSource, GapRecorder) {
    let source = HomeTimelineSource(authors: [alice, bob])
    let recorder = GapRecorder()
    source.addApplyObserver { recorder.batches.append($0) }
    source.gapLoadRequested = { id, range, _ in recorder.loads.append((id, range)) }
    source.showGaps(gaps)
    source.start(page, cut: false)
    recorder.tick(source)
    source.growthHold = hold
    return (source, recorder)
  }

  /// Decision 0002, "Gap load": when the gap row is the anchor (the post above it only a few points on screen), the
  /// posts a load brings right above it push it down, and that post stays where it is. The `gapRowHeld` mutant keeps
  /// the gap row instead, which moves the post above it up by the loaded posts.
  @Test(arguments: [false, true])
  func anAnchoredGapRowsLoadKeepsThePostAboveItInPlace(mutated: Bool) throws {
    let (source, _) = start(gaps: [gap])
    let sim = ContainerSimulation(home: source, mutant: mutated ? .gapRowHeld : nil)
    defer { sim.tearDown() }
    sim.beginSetup("scroll")
    for _ in 0..<20 {
      let index = try #require(sim.controller.indexByID[gapID])
      let delta = (sim.controller.layout.top(of: index) - 10 - sim.controller.rulerY).rounded()
      if abs(delta) < 1 { break }
      sim.step(scroll: delta)
    }
    let above = source.rowIDs[40 - 1]
    let before = try #require(sim.offset(of: above))
    sim.begin("gap load", moving: false)
    sim.step { source.loadGap(gapID) }
    sim.step { source.receive([Fix.event(bob, 2_500), Fix.event(bob, 2_400)]) }
    sim.step()
    let after = try #require(sim.offset(of: above))
    if mutated {
      #expect(abs(after - before) > 1)
      #expect(sim.violations.contains { [.anchorMoved, .anchorLost].contains($0.kind) })
    } else {
      #expect(abs(after - before) <= ContainerSimulation.threshold)
      #expect(sim.gapAnchorHolds == 1)
      #expect(sim.violations.isEmpty, "\(sim.violations)")
    }
  }
}

/// The batches a source applied and the gap loads it asked for.
@MainActor
private final class GapRecorder {
  var batches: [TimelineApplyBatch] = []
  var loads: [(TimelineRowID, ClosedRange<Int64>)] = []
  var time = 1_000.0

  func tick(_ source: HomeTimelineSource) {
    time += 1.0 / 60
    source.tick(now: time)
  }
}
