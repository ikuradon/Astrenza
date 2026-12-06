import SwiftUI
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza

/// Proves the plan 4.5(a) layout policy on the real row view: every policy-compliant resolve leaves
/// the row height unchanged (exact after pixel rounding), and unclamped growth changes it by exactly
/// the scheduled amount. Runs at the default and at a large Dynamic Type size.
@MainActor
struct TimelineRowLayoutPolicyTests {
  static let seed: UInt64 = 2_026_120_6
  static let width: CGFloat = 393
  static let displayScale: CGFloat = 3
  static let eventCount = 600

  @Test(arguments: [DynamicTypeSize.large, .xxxLarge])
  func policyResolvesKeepHeightAndGrowthAddsExactly(size: DynamicTypeSize) {
    let timeline = SyntheticTimeline(seed: Self.seed, count: Self.eventCount)
    let measurer = RowMeasurer(size: size)
    var partCoverage: [RowPart: Int] = [:]
    var resolveCoverage: [ResolvablePart: Int] = [:]
    var growthCount = 0
    var generator = SeededGenerator(seed: Self.seed)

    for event in timeline.events {
      var state = RowResolveState()
      var height = measurer.height(event, state)
      for part in event.parts { partCoverage[part, default: 0] += 1 }
      let schedule = ResolveScheduleBuilder.schedule(for: event, timeScale: 1, using: &generator)
      for resolve in schedule {
        state.apply(resolve.effect)
        let next = measurer.height(event, state)
        let expected = height + Self.pixels(CGFloat(resolve.effect.expectedHeightDelta))
        #expect(
          next == expected,
          "seed \(Self.seed) size \(size) row \(event.id) \(resolve.effect): \(height) -> \(next) px, expected \(expected)"
        )
        switch resolve.effect {
        case .part(let part): resolveCoverage[part, default: 0] += 1
        case .unclampedGrowth: growthCount += 1
        case .counts: break
        }
        height = next
      }
      // Mute added by the user while visible (PROPOSED default): dims in place, same height.
      state.isDimmedByMute = true
      let dimmed = measurer.height(event, state)
      #expect(dimmed == height, "seed \(Self.seed) size \(size) row \(event.id): mute dimming changed height")
    }

    for part in RowPart.allCases {
      let minimum = part == .gap ? 1 : 5
      #expect(partCoverage[part, default: 0] >= minimum, "seed \(Self.seed): row part \(part) under-covered")
    }
    for part in ResolvablePart.allCases {
      #expect(resolveCoverage[part, default: 0] >= 5, "seed \(Self.seed): resolve \(part) under-covered")
    }
    #expect(growthCount >= 20, "seed \(Self.seed): too few unclamped growth resolves")
  }

  /// User-started growth is the only allowed growth besides unclamped resolves: revealing a content
  /// warning grows the row; it never shrinks.
  @Test func contentWarningRevealIsUserStartedGrowth() {
    let timeline = SyntheticTimeline(seed: Self.seed, count: Self.eventCount)
    let measurer = RowMeasurer(size: .large)
    let warned = timeline.events.filter { $0.contentWarning != nil }
    #expect(!warned.isEmpty)
    for event in warned {
      let covered = measurer.height(event, RowResolveState())
      let revealed = measurer.height(event, RowResolveState(isExpanded: true, isContentRevealed: true))
      #expect(revealed >= covered, "seed \(Self.seed) row \(event.id)")
    }
  }

  @Test(arguments: [DynamicTypeSize.large, .xxxLarge])
  func mentionImageHasTheSameBoxInBothStates(size: DynamicTypeSize) {
    let timeline = SyntheticTimeline(seed: Self.seed, count: 10)
    for author in timeline.authors {
      let unresolved = MentionLabelImage.render(author: author, resolved: false, size: size)
      let resolved = MentionLabelImage.render(author: author, resolved: true, size: size)
      #expect(unresolved.image.size == resolved.image.size, "\(author.displayName) \(size)")
      #expect(unresolved.image.size == MentionLabelImage.boxSize(for: author, size: size))
      #expect(unresolved.baselineOffset == resolved.baselineOffset)
    }
  }

  /// Height in whole device pixels, so comparisons are exact.
  static func pixels(_ value: CGFloat) -> Int {
    Int((value * displayScale).rounded())
  }
}

/// Measures `TimelineRowView` with `UIHostingController.sizeThatFits` at a fixed width.
@MainActor
private struct RowMeasurer {
  let size: DynamicTypeSize
  let host = UIHostingController(rootView: AnyView(EmptyView()))

  /// Row height in device pixels.
  func height(_ event: SyntheticEvent, _ state: RowResolveState) -> Int {
    host.rootView = AnyView(
      TimelineRowView(row: TimelineRowModel(event: event, state: state)).environment(\.dynamicTypeSize, size))
    let fitted = host.sizeThatFits(
      in: CGSize(width: TimelineRowLayoutPolicyTests.width, height: .greatestFiniteMagnitude))
    return TimelineRowLayoutPolicyTests.pixels(fitted.height)
  }
}
