import QuartzCore
import TimelineSources
import TimelineSpikeKit
import UIKit

/// Measures rows ahead of time, one row per frame (plan 4.5 c, prefetch), so a scroll rarely
/// has to measure a row synchronously when it comes within `prefetchScreens` of the viewport.
extension CollectionTimelineController {
  /// Rows up to this many viewport heights away are measured ahead.
  static let aheadScreens: CGFloat = 3

  func startMeasuringAhead() {
    guard aheadLink == nil else { return }
    let target = CollectionFrameTarget { [weak self] in self?.measureAhead() }
    let link = CADisplayLink(target: target, selector: #selector(CollectionFrameTarget.step(_:)))
    link.add(to: .main, forMode: .common)
    aheadLink = link
    aheadTarget = target
  }

  func stopMeasuringAhead() {
    aheadLink?.invalidate()
    aheadLink = nil
    aheadTarget = nil
  }

  /// One slice per frame: re-checks one stale row near the viewport, else measures the unmeasured row
  /// nearest the viewport (below and above alternately). Any height difference is compensated. Called by
  /// the display link; the container simulation calls it once per simulated frame instead.
  func measureAhead() {
    guard let collectionView, let motion = scrollMotion else { return }
    // Only while the list rests: during a drag, a fling, a scripted scroll or a closing refresh band every frame
    // counts.
    let offset = collectionView.contentOffset.y
    defer { lastAheadOffset = offset }
    guard !motion.tracking, !motion.decelerating, !momentum.isHolding, offset == lastAheadOffset else { return }
    guard let heightCache, collectionView.bounds.height > 0, layout.count == ids.count,
      let index = nextRowToMeasure(in: collectionView, heightCache), let row = source.row(ids[index])
    else { return }
    let old = heightCache.isMeasured(ids[index]) ? heightCache.height(ids[index]) : nil
    let new = heightCache.measure(row)
    guard new != old else { return }
    log("measureAhead", delta: new - (old ?? heightCache.estimate), rows: [ids[index]])
    preservingAnchor { layout.updateHeights([index: new]) }
  }

  private func nextRowToMeasure(in collectionView: UICollectionView, _ heightCache: RowHeightCache) -> Int? {
    let reach = collectionView.bounds.height * Self.aheadScreens
    let ahead = layout.indices(
      from: collectionView.contentOffset.y - reach,
      to: collectionView.contentOffset.y + collectionView.bounds.height + reach)
    let visible = layout.indices(
      from: collectionView.contentOffset.y, to: collectionView.contentOffset.y + collectionView.bounds.height)
    // A stale row in a fixed order (never the set's iteration order, which differs between launches): the
    // one nearest the visible rows by layout index, the upper one of two equally near.
    let stale = heightCache.stale.compactMap { indexByID[$0] }.filter { ahead.contains($0) }
    if let index = stale.min(by: { Self.correctionPriority($0, visible) < Self.correctionPriority($1, visible) }) {
      return index
    }
    var below = visible.upperBound
    var above = visible.lowerBound - 1
    while below < ahead.upperBound || above >= ahead.lowerBound {
      for index in [below, above] where ahead.contains(index) && !heightCache.isMeasured(ids[index]) {
        return index
      }
      below += 1
      above -= 1
    }
    return nil
  }

  /// Rows up to this many viewport heights away are resolved ahead (decision 0002, "Resolvers").
  static let resolveAheadScreens: CGFloat = 2

  /// The rows the resolvers serve: those on screen, then the ones within `resolveAheadScreens` of it, under a finger first
  /// those it moves the list to. In a glide the rows around the place where the list stops, and of those it passes only
  /// the last screen: at UIKit's rate it needs over a second for that one, however far it was flung, and what comes
  /// earlier flies past (decision 0002, "Scheduling").
  func resolveWindow() -> TimelineResolveWindow? {
    guard let collectionView, let motion = scrollMotion, collectionView.bounds.height > 0, layout.count == ids.count,
      !ids.isEmpty
    else { return nil }
    let height = collectionView.bounds.height
    let reach = height * Self.resolveAheadScreens
    let offset = collectionView.contentOffset.y
    guard motion.tracking || motion.decelerating else { return resolveWindow(at: offset, above: reach, below: reach) }
    if motion.tracking {
      return resolveWindow(at: offset, above: reach, below: reach, goesDown ? .belowFirst : .aboveFirst)
    }
    return landing.map {
      resolveWindow(
        at: $0, above: goesDown ? height : reach, below: goesDown ? reach : height,
        goesDown ? .aboveFirst : .belowFirst)
    }
  }

  private enum ResolveOrder {
    /// As `measureAhead` measures.
    case alternately
    case aboveFirst
    case belowFirst
  }

  /// The rows of the screen at `offset` from the top, then those within `above` and `below` of it, nearest first.
  private func resolveWindow(
    at offset: CGFloat, above: CGFloat, below: CGFloat, _ order: ResolveOrder = .alternately
  ) -> TimelineResolveWindow {
    let bottom = offset + (collectionView?.bounds.height ?? 0)
    let visible = layout.indices(from: offset, to: bottom)
    let near = layout.indices(from: offset - above, to: bottom + below)
    let after = Array(visible.upperBound..<max(near.upperBound, visible.upperBound))
    let before = Array((min(near.lowerBound, visible.lowerBound)..<visible.lowerBound).reversed())
    let ahead: [Int] =
      switch order {
      case .belowFirst: after + before
      case .aboveFirst: before + after
      case .alternately:
        (0..<max(after.count, before.count)).flatMap { step in
          [after, before].compactMap { $0.indices.contains(step) ? $0[step] : nil }
        }
      }
    return TimelineResolveWindow(visible: visible.map { ids[$0] }, ahead: ahead.map { ids[$0] })
  }

  /// Order in which stale rows are re-checked: distance in rows from the visible rows (0 inside them),
  /// then layout index.
  static func correctionPriority(_ index: Int, _ visible: Range<Int>) -> (distance: Int, index: Int) {
    let distance =
      if index < visible.lowerBound {
        visible.lowerBound - index
      } else if index >= visible.upperBound {
        index - visible.upperBound + 1
      } else {
        0
      }
    return (distance, index)
  }
}

/// `CADisplayLink` needs an Objective-C target; this one forwards to a closure.
@MainActor
final class CollectionFrameTarget: NSObject {
  private let handler: @MainActor () -> Void

  init(handler: @escaping @MainActor () -> Void) {
    self.handler = handler
  }

  @objc func step(_ link: CADisplayLink) {
    handler()
  }
}
