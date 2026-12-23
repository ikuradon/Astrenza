import TimelineRows

@testable import TimelineSources

/// A list hold driven by the test: the collection controller's latch over a scripted scroll state.
@MainActor
final class FakeHold: TimelineGrowthHold {
  var latch = MomentumLatch()
  var decelerating = false
  var tracking = false
  var band: Set<TimelineRowID> = []

  func pollMomentum() -> GrowthHoldRelease? { latch.poll(decelerating: decelerating, tracking: tracking) }
  func holds(_ id: TimelineRowID) -> Bool { latch.holds(id) { band.contains(id) } }
  func holdsStructure() -> Bool { latch.holdsStructure }
  var releasesPerFrame: Bool { latch.perFrame }
  var scrollState: GrowthHoldScrollState { GrowthHoldScrollState(decelerating: decelerating, tracking: tracking) }
  /// Rule R11: every late change's position is on screen (else off screen).
  var onScreen = false
  /// The rows on screen while others are not.
  var rowsOnScreen: Set<TimelineRowID> = []
  func isOnScreen(_ position: TimelineLatePosition) -> Bool {
    onScreen || position.rowID.map(rowsOnScreen.contains) ?? false
  }
  /// How many screens below the reader every row is (`nil`: no list geometry).
  var distance: Double?
  func screens(to row: TimelineRowID) -> Double? { distance }
  /// The list rests at its top and scrolls to new posts.
  var isFollowing = false
  /// A jump ends the deceleration (the next poll reports the momentum's end).
  func stopMomentum() { decelerating = false }
  /// The rows the resolvers serve (none: no list geometry).
  var window: TimelineResolveWindow?
  func resolveWindow() -> TimelineResolveWindow? { window }
}
