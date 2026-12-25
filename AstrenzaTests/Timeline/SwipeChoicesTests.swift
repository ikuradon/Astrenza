import CoreGraphics
import Testing

@testable import Astrenza

/// What the swipes on a post do (docs/spec.md, W10 and "Gestures and feedback").
@MainActor
struct SwipeChoicesTests {
  @Test(
    arguments: [
      (40, nil), (64, .reply), (400, .reply), (-63, nil), (-64, .repost), (-167, .repost), (-168, .conversation),
    ] as [(CGFloat, SwipeAction?)])
  func theDefaultsAreTheSwipesThereAlwaysWere(movement: CGFloat, action: SwipeAction?) {
    #expect(SwipeChoices().action(movedBy: movement) == action)
  }

  /// A side with nothing on it does not move the row, and a long swipe alone still shows what it leads to.
  @Test func aSideCanBeEmptyOrHaveOnlyALongSwipe() {
    var choices = SwipeChoices()
    choices[.shortRight] = nil
    #expect(choices.nearest(towards: 1) == nil && choices.action(movedBy: 400) == nil)
    choices[.longRight] = .zap
    #expect(choices.nearest(towards: 1) == .zap)
    #expect(choices.action(movedBy: 100) == nil && choices.action(movedBy: 168) == .zap)
    // Somebody who cannot be zapped.
    #expect(choices.filter { $0 != .zap }.nearest(towards: 1) == nil)
    #expect(SwipeChoices(stored: choices.stored) == choices)
  }
}
