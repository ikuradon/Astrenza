import Testing
import TimelineRows
import UIKit

@testable import Astrenza
@testable import TimelineSources

/// For which rows the list lets pictures load while it moves (decision 0002, "Scheduling").
@MainActor
@Suite(.serialized)
struct ResolveWindowTests {
  /// Under a finger the screen, then what the list moves to, then what it leaves. In a glide the place where it ends,
  /// and not what flies past.
  @Test func aGlideLoadsForThePlaceWhereItEnds() throws {
    let store = TimelineStore(seed: 1, eventCount: 200, timeScale: 1, resolvesEnabled: false)
    let list = CollectionTimelineController(source: store, dynamicTypeSize: .large, activation: .none, mutant: nil)
    let window = try HomeLatePictureTests.window(showing: list)
    defer { window.isHidden = true }
    window.layoutIfNeeded()
    let view = try #require(list.collectionView)
    let height = view.bounds.height
    let motion = ScriptedMomentum()
    list.momentumSource = motion
    /// The first and the last row of it, by their places in the list.
    func rows(_ ids: [TimelineRowID]) -> ClosedRange<Int>? {
      let places = ids.compactMap { list.indexByID[$0] }
      return places.min().flatMap { first in places.max().map { first...$0 } }
    }

    motion.isTracking = true
    view.contentOffset.y += 5 * height
    let onScreen = list.layout.indices(from: view.contentOffset.y, to: view.contentOffset.y + height)
    let held = try #require(list.resolveWindow())
    #expect(rows(held.visible) == onScreen.lowerBound...(onScreen.upperBound - 1))
    #expect(held.ahead.first.flatMap { list.indexByID[$0] } == onScreen.upperBound)
    let last = held.ahead.last.flatMap { list.indexByID[$0] }
    #expect(last == rows(held.ahead)?.lowerBound && last ?? .max < onScreen.lowerBound)

    let end = view.contentOffset.y + 12 * height
    var target = CGPoint(x: 0, y: end)
    list.scrollViewWillEndDragging(view, withVelocity: CGPoint(x: 0, y: 4), targetContentOffset: &target)
    (motion.isTracking, motion.isDecelerating) = (false, true)
    let landing = list.layout.indices(from: end, to: end + height)
    let glide = try #require(list.resolveWindow())
    #expect(rows(glide.visible) == landing.lowerBound...(landing.upperBound - 1))
    #expect(glide.ahead.first.flatMap { list.indexByID[$0] } == landing.lowerBound - 1)
    #expect(try #require(rows(glide.ahead)).lowerBound > onScreen.upperBound)
  }
}
