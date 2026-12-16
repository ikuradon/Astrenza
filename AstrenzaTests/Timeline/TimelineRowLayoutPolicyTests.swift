import SwiftUI
import Testing
import TimelineSpikeKit
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// Proves the plan 4.5(a) layout policy on the real row view: every policy-compliant resolve leaves
/// the row height unchanged (exact after pixel rounding), and unclamped growth changes it by exactly
/// the scheduled amount. Runs at the default and at a large Dynamic Type size, at the common width and
/// at the narrowest supported width (320 pt), where inline content wraps most. Coverage counts only
/// parts and resolves that were rendered: content under a content-warning cover is not, so events with
/// a warning are also run revealed.
@MainActor
struct TimelineRowLayoutPolicyTests {
  static let seed: UInt64 = 2_026_120_6
  nonisolated static let widths: [CGFloat] = [393, 320]
  static let displayScale: CGFloat = 3
  static let eventCount = 600

  /// Resolvable parts drawn inside the note content, hidden while a content-warning cover is shown.
  static let coveredResolves: Set<ResolvablePart> = [.customEmoji, .mentionProfiles, .media, .linkPreview, .quote]
  /// Row parts hidden while a content-warning cover is shown.
  static let coveredParts: Set<RowPart> = [
    .shortText, .longText, .customEmoji, .mention, .inlineNoteReference, .mediaWithDim, .mediaWithoutDim, .gallery,
    .linkPreview, .quoteCard, .mutedQuote,
  ]

  /// Coverage of one run: rendered parts and resolves only.
  struct Coverage {
    var parts: [RowPart: Int] = [:]
    var resolves: [ResolvablePart: Int] = [:]
    var growth = 0
  }

  @Test(arguments: [DynamicTypeSize.large, .xxxLarge], widths)
  func policyResolvesKeepHeightAndGrowthAddsExactly(size: DynamicTypeSize, width: CGFloat) {
    let timeline = SyntheticTimeline(seed: Self.seed, count: Self.eventCount)
    let measurer = RowMeasurer(size: size, width: width)
    var coverage = Coverage()
    var generator = SeededGenerator(seed: Self.seed)
    let label = "seed \(Self.seed) size \(size) width \(width)"

    for event in timeline.events {
      for revealed in event.contentWarning == nil ? [false] : [false, true] {
        var state = RowResolveState(isContentRevealed: revealed)
        var height = measurer.height(event, state)
        for part in event.parts where Self.isRendered(part, event, state) { coverage.parts[part, default: 0] += 1 }
        let schedule = ResolveScheduleBuilder.schedule(for: event, timeScale: 1, using: &generator)
        for resolve in schedule {
          state.apply(resolve.effect)
          let next = measurer.height(event, state)
          let expected = height + Self.pixels(CGFloat(resolve.effect.expectedHeightDelta))
          #expect(
            next == expected,
            "\(label) row \(event.id) \(resolve.effect): \(height) -> \(next) px, expected \(expected)")
          switch resolve.effect {
          case .part(let part) where Self.isRendered(part, event, state): coverage.resolves[part, default: 0] += 1
          case .unclampedGrowth: coverage.growth += 1
          default: break
          }
          height = next
        }
        // Mute added by the user while visible (owner decision): dims in place, same height.
        state.isDimmedByMute = true
        #expect(measurer.height(event, state) == height, "\(label) row \(event.id): mute dimming changed height")
      }
    }
    Self.checkCoverage(coverage, label: label)
  }

  static func checkCoverage(_ coverage: Coverage, label: String) {

    for part in RowPart.allCases {
      let minimum = part == .gap ? 1 : 5
      #expect(coverage.parts[part, default: 0] >= minimum, "\(label): rendered row part \(part) under-covered")
    }
    for part in ResolvablePart.allCases {
      #expect(coverage.resolves[part, default: 0] >= 5, "\(label): rendered resolve \(part) under-covered")
    }
    #expect(coverage.growth >= 20, "\(label): too few unclamped growth resolves")
  }

  /// Whether `part` is drawn: content under a shown content-warning cover is not.
  static func isRendered(_ part: ResolvablePart, _ event: SyntheticEvent, _ state: RowResolveState) -> Bool {
    !isCovered(event, state) || !coveredResolves.contains(part)
  }

  static func isRendered(_ part: RowPart, _ event: SyntheticEvent, _ state: RowResolveState) -> Bool {
    !isCovered(event, state) || !coveredParts.contains(part)
  }

  static func isCovered(_ event: SyntheticEvent, _ state: RowResolveState) -> Bool {
    guard case .note = event.kind else { return false }
    return event.contentWarning != nil && !state.isContentRevealed
  }

  /// Known nonzero expansions: revealing a warned note with a link preview grows the row by at least the
  /// card plus its spacing minus the cover, and "show more" on a long body grows it.
  @Test(arguments: widths)
  func userStartedExpansionsGrowByAKnownAmount(width: CGFloat) throws {
    let timeline = SyntheticTimeline(seed: Self.seed, count: Self.eventCount)
    let measurer = RowMeasurer(size: .large, width: width)
    let source = try #require(timeline.events.first { $0.linkPreview != nil && $0.kind == .note })
    let warned = SyntheticEvent(
      id: source.id, kind: .note, author: source.author, replyTo: nil, body: source.body,
      contentWarning: "fixture", media: nil, linkPreview: source.linkPreview, quote: nil,
      finalCounts: source.finalCounts)
    let covered = measurer.height(warned, RowResolveState())
    let revealed = measurer.height(warned, RowResolveState(isContentRevealed: true))
    let minimum = Self.pixels(
      TimelineLayoutPolicy.linkPreviewHeight + 8 - TimelineLayoutPolicy.contentWarningHeight)
    #expect(minimum > 0)
    #expect(
      revealed - covered >= minimum, "width \(width): reveal grew \(revealed - covered) px, expected >= \(minimum)")
    let long = try #require(timeline.events.first { $0.body.isLong && $0.kind == .note && $0.contentWarning == nil })
    let collapsed = measurer.height(long, RowResolveState())
    let expanded = measurer.height(long, RowResolveState(isExpanded: true))
    #expect(expanded > collapsed, "width \(width) row \(long.id): show more did not grow the row")
  }

  /// User-started growth is the only allowed growth besides unclamped resolves: revealing a content
  /// warning grows the row; it never shrinks.
  @Test func contentWarningRevealIsUserStartedGrowth() {
    let timeline = SyntheticTimeline(seed: Self.seed, count: Self.eventCount)
    let measurer = RowMeasurer(size: .large, width: Self.widths[0])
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
  let width: CGFloat
  let host = UIHostingController(rootView: AnyView(EmptyView()))

  /// Row height in device pixels.
  func height(_ event: SyntheticEvent, _ state: RowResolveState) -> Int {
    host.rootView = AnyView(
      TimelineRowView(row: TimelineRowModel(synthetic: event, state: state)).environment(\.dynamicTypeSize, size))
    let fitted = host.sizeThatFits(
      in: CGSize(width: width, height: .greatestFiniteMagnitude))
    return TimelineRowLayoutPolicyTests.pixels(fitted.height)
  }
}
