import Testing

@testable import TimelineSpikeKit

struct SeededGeneratorTests {
  @Test func sameSeedSameSequence() {
    var first = SeededGenerator(seed: 123)
    var second = SeededGenerator(seed: 123)
    #expect((0..<100).map { _ in first.next() } == (0..<100).map { _ in second.next() })
  }

  @Test func forksAreIndependentAndStable() {
    let base = SeededGenerator(seed: 5)
    var forkA = base.fork(1)
    var forkB = base.fork(2)
    var forkAAgain = base.fork(1)
    let valueA = forkA.next()
    #expect(valueA != forkB.next())
    #expect(valueA == forkAAgain.next())
  }

  @Test func unitStaysInRange() {
    var generator = SeededGenerator(seed: 1)
    for _ in 0..<10_000 {
      let value = generator.unit()
      #expect(value >= 0 && value < 1)
    }
  }
}

struct SyntheticTimelineTests {
  @Test func tenThousandEventsWithOneGapInTheMiddle() {
    let timeline = SyntheticTimeline(seed: 1)
    #expect(timeline.events.count == SyntheticTimeline.defaultEventCount + 1)
    let gapIndex = timeline.events.firstIndex { $0.id == timeline.gapID }
    #expect(gapIndex == SyntheticTimeline.defaultEventCount / 2)
    #expect(Set(timeline.events.map(\.id)).count == timeline.events.count)
  }

  @Test func deterministicForASeed() {
    #expect(SyntheticTimeline(seed: 77, count: 500).events == SyntheticTimeline(seed: 77, count: 500).events)
    #expect(SyntheticTimeline(seed: 77, count: 500).events != SyntheticTimeline(seed: 78, count: 500).events)
  }

  @Test func everyRowPartAppears() {
    for seed in UInt64(0)..<5 {
      let parts = SyntheticTimeline(seed: seed, count: 2_000).events.reduce(into: Set<RowPart>()) {
        $0.formUnion($1.parts)
      }
      #expect(parts == Set(RowPart.allCases), "seed \(seed): missing \(Set(RowPart.allCases).subtracting(parts))")
    }
  }

  @Test func insertAndGapFactoriesUseDistinctIds() {
    var timeline = SyntheticTimeline(seed: 3, count: 100)
    let inserts = timeline.topInserts.makeEvents(count: 50)
    let fill = timeline.gapFill.makeEvents(count: 50)
    let all = timeline.events.map(\.id) + inserts.map(\.id) + fill.map(\.id)
    #expect(Set(all).count == all.count)
  }
}

struct ResolveScheduleTests {
  @Test func delaysStayInRangeAndScaleWithTimeScale() {
    let timeline = SyntheticTimeline(seed: 11, count: 1_000)
    for timeScale in [1.0, 0.25] {
      var generator = SeededGenerator(seed: 11)
      for event in timeline.events {
        for resolve in ResolveScheduleBuilder.schedule(for: event, timeScale: timeScale, using: &generator) {
          #expect(resolve.delay >= 0 && resolve.delay <= 3 * timeScale, "seed 11")
          #expect(resolve.rowID == event.id)
        }
      }
    }
  }

  @Test func everyLatePartGetsAPolicyResolveAndGrowthIsInRange() {
    let timeline = SyntheticTimeline(seed: 12, count: 2_000)
    var generator = SeededGenerator(seed: 12)
    var growthCount = 0
    for event in timeline.events {
      let schedule = ResolveScheduleBuilder.schedule(for: event, timeScale: 1, using: &generator)
      let parts = Set(schedule.compactMap { if case .part(let part) = $0.effect { part } else { nil } })
      #expect(parts == Set(ResolveScheduleBuilder.resolvableParts(of: event)), "seed 12 \(event.id)")
      for resolve in schedule where resolve.effect.isGrowth {
        growthCount += 1
        #expect((20...300).contains(resolve.effect.expectedHeightDelta), "seed 12")
      }
      if case .gap = event.kind { #expect(schedule.isEmpty) }
    }
    #expect(growthCount > 100)
  }

  @Test func policyEffectsHaveNoHeightDelta() {
    #expect(ResolveEffect.part(.media).expectedHeightDelta == 0)
    #expect(ResolveEffect.counts(.zero).expectedHeightDelta == 0)
    #expect(ResolveEffect.unclampedGrowth(points: 42).expectedHeightDelta == 42)
    var state = RowResolveState()
    state.apply(.unclampedGrowth(points: 20))
    state.apply(.unclampedGrowth(points: 30))
    state.apply(.part(.quote))
    #expect(state.extraHeight == 50)
    #expect(state.isResolved(.quote))
  }
}

struct ScenarioTests {
  @Test func deterministicForASeed() {
    #expect(SpikeScenario(seed: 4) == SpikeScenario(seed: 4))
    #expect(SpikeScenario(seed: 4) != SpikeScenario(seed: 5))
  }

  @Test func fullScenarioCoversEveryPhaseKind() {
    let kinds = Set(SpikeScenario(seed: 1).steps.map(\.phase))
    #expect(kinds == Set(ProbePhaseKind.allCases))
  }

  @Test func timeScaleCompressesDurationsAndInsertTimes() {
    let normal = SpikeScenario(seed: 2)
    let fast = SpikeScenario(seed: 2, timeScale: 0.25)
    #expect(fast.steps.count == normal.steps.count)
    for (slow, quick) in zip(normal.steps, fast.steps) where slow.phase != .scriptedScroll {
      #expect(abs(quick.duration - slow.duration * 0.25) < 1e-9, "seed 2 step \(slow.index)")
    }
  }

  @Test func topInsertsAreOneToFiveEvents() {
    for seed in UInt64(0)..<20 {
      for step in SpikeScenario(seed: seed).steps {
        guard case .topInserts(let inserts) = step.action else { continue }
        #expect(!inserts.isEmpty, "seed \(seed)")
        #expect(inserts.allSatisfy { (1...5).contains($0.count) && $0.offset <= step.duration }, "seed \(seed)")
      }
    }
  }

  @Test func dragsAndFlingsHaveGrowthAboveTheAnchor() {
    for seed in UInt64(0)..<20 {
      for step in SpikeScenario(seed: seed).steps where step.phase == .drag || step.phase == .fling {
        #expect(!step.injectedGrowth.isEmpty, "seed \(seed)")
        #expect(step.growthPlacement == .aboveAnchors, "seed \(seed)")
        for injection in step.injectedGrowth {
          guard case .aboveTopAnchor(let rows) = injection.target else {
            Issue.record("seed \(seed): growth not above the anchor")
            continue
          }
          #expect(rows >= 1)
        }
      }
    }
  }

  @Test func secondaryAnchorOnlyWhenAllGrowthIsAbove() {
    for step in SpikeScenario(seed: 3).steps where step.checksSecondaryAnchor {
      #expect(step.growthPlacement != .belowTopAnchor)
      #expect(step.phase.isStatic)
      #expect(step.injectedGrowth.allSatisfy { if case .aboveTopAnchor = $0.target { true } else { false } })
    }
  }

  @Test func staticScenarioHasNoGrowthOrInserts() {
    let scenario = SpikeScenario(seed: 8, kind: .staticOnly)
    #expect(scenario.steps.allSatisfy { $0.growthPlacement == .none && $0.injectedGrowth.isEmpty })
    #expect(scenario.steps.contains { $0.phase == .drag })
    #expect(scenario.steps.contains { $0.phase == .fling })
    #expect(scenario.steps.first?.phase == .idle)
  }

  @Test func growthPlacementGate() {
    #expect(GrowthPlacement.aboveAnchors.allowsGrowth(rowIndex: 4, topAnchorIndex: 5))
    #expect(!GrowthPlacement.aboveAnchors.allowsGrowth(rowIndex: 5, topAnchorIndex: 5))
    #expect(GrowthPlacement.belowTopAnchor.allowsGrowth(rowIndex: 6, topAnchorIndex: 5))
    #expect(!GrowthPlacement.none.allowsGrowth(rowIndex: 0, topAnchorIndex: 5))
    #expect(RelativeRowTarget.aboveTopAnchor(rows: 2).resolve(topAnchorIndex: 5, rowCount: 10) == 3)
    #expect(RelativeRowTarget.aboveTopAnchor(rows: 9).resolve(topAnchorIndex: 5, rowCount: 10) == nil)
  }
}
