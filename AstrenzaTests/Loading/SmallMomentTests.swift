import NostrKit
import SwiftUI
import Testing
import UIKit

@testable import Astrenza

/// The small surprises of a moment and of the quiet places (docs/spec.md, "Small surprises").
@MainActor
struct SmallMomentTests {
  /// A fourth of the hearts is the planet, another fourth has the moon, and half of the reposts and lines have theirs.
  @Test func chanceKeepsTheShares() {
    let throwing = (0..<1_000).map { (Double($0) + 0.5) / 1_000 }
    for (moments, shares) in [
      ([SmallMoment.heartPlanet, .heartMoon], [250, 250, 500]), ([.repostMoon], [500, 500]),
      ([.linePlanet], [500, 500]),
    ] {
      let picked = throwing.map { SmallMoment.picked(from: moments, by: $0) }
      #expect((moments.map(Optional.some) + [nil]).map { moment in picked.count { $0 == moment } } == shares)
    }
    #expect(SmallMoment.next(of: SmallMoment.allCases) == nil, "a test hangs on chance")
  }

  /// The cell draws another post, or the heart was taken back, before the moment is over.
  @Test func aMomentPlaysOnlyWhereTheTapWasAndHolds() throws {
    let (post, other) = (try id("a"), try id("b"))
    let moment = PostMoment(.heartPlanet, on: post)
    #expect(moment.shown(on: post, isDone: true) == .heartPlanet)
    #expect(moment.shown(on: other, isDone: true) == nil)
    #expect(moment.shown(on: post, isDone: false) == nil)
  }

  /// Once over, a moment at a button is not seen, and nothing of any surprise is there once its cell is hidden.
  @Test func nothingIsLeftOfASurprise() throws {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    let moments: [SurpriseDrawing] = [.heartMoon(isBehind: true), .heartMoon(isBehind: false), .repostMoon]
    for (index, drawing) in (moments + [.heartPlanet, .moonsLand, .flag, .envelope]).enumerated() {
      let view = SurpriseView(drawing)
      window.addSubview(view)
      let layers = view.middle.sublayers ?? []
      #expect(!layers.isEmpty)
      if index < moments.count { #expect(layers.allSatisfy { $0.opacity == 0 }) }
      view.isHidden = true
      #expect(view.middle.sublayers == nil)
      view.isHidden = false
      #expect(view.middle.sublayers?.count == layers.count)
      view.removeFromSuperview()
      #expect(view.middle.sublayers == nil)
    }
  }

  /// "Reduce Motion".
  @Test func withoutMotionThereIsNoSurprise() {
    let view = SurpriseView(.flag)
    view.start(isStill: true)
    #expect(view.middle.sublayers == nil)
  }

  /// One after the other far beyond the threshold, all within a thumb's way, and none in the space of a refresh.
  @Test func theStarsFollowTheFinger() {
    func lit(_ open: CGFloat) -> Int {
      PullStarsView.stars.indices.count { PullStarsView.part(of: $0, open: open) == 1 }
    }
    #expect(
      [ListPull.band, 84, 100].allSatisfy { open in
        PullStarsView.stars.indices.allSatisfy { PullStarsView.part(of: $0, open: open) == 0 }
      })
    #expect([104, 109, 114, 119, 124, 129, 134].map(lit) == [1, 2, 3, 4, 5, 6, 7])
    #expect(lit(116) == 3, "they do not go out on the way back")
  }

  private func id(_ digit: String) throws -> EventID { try #require(EventID(hex: String(repeating: digit, count: 64))) }
}
