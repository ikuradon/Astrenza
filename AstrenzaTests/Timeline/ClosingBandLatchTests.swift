import Testing
import TimelineSpikeKit

@testable import Astrenza
@testable import TimelineSources

/// The momentum hold's latch while the refresh control's band closes at the list's top (decision 0002 "Hold"): decided
/// once at the control's end, ended by the return's end, by the list resting for the latch's bound, never by a frame
/// that only looks at the top.
struct ClosingBandLatchTests {
  /// The refresh control's band closing at the list's top holds every change, decided once at the end of the control:
  /// still above the top, or a finger on the list, keeps it; back at the top with no finger on it ends it, and
  /// everything is released once.
  @Test func aClosingBandHoldsUntilTheListRestsAtItsTop() {
    var latch = MomentumLatch()
    latch.beginClosing()
    #expect(latch.holdsStructure)
    do {
      let value = latch.holds(TimelineRowID("a")) { false }
      #expect(value, "a row's growth during the closing band")
    }
    do {
      let value = latch.poll(decelerating: false, tracking: false, returning: true)
      #expect(value == nil && latch.isClosing, "released above the top")
    }
    do {
      let value = latch.poll(decelerating: false, tracking: true, returning: false)
      #expect(value == nil && latch.isClosing, "released with a finger on the list")
    }
    do {
      let value = latch.poll(decelerating: false, tracking: false, returning: false)
      #expect(value == .stopped)
    }
    #expect(!latch.isHolding && !latch.holdsStructure && latch.heldRows.isEmpty)
    do {
      let value = latch.poll(decelerating: false, tracking: false, returning: false)
      #expect(value == nil, "released twice")
    }
  }

  /// A momentum and a closing band hold together: whichever ends first releases nothing, the other's end releases
  /// everything (a touch that lets the list bounce back during the closing, or a momentum the end interrupts).
  @Test func aMomentumAndAClosingBandReleaseOnlyWhenBothEnded() {
    var bounce = MomentumLatch()
    bounce.beginClosing()
    _ = bounce.poll(decelerating: false, tracking: true, returning: true)
    do {
      let value = bounce.poll(decelerating: true, tracking: false, returning: true)
      #expect(value == nil && bounce.isActive && bounce.isClosing)
    }
    do {
      let value = bounce.poll(decelerating: false, tracking: false, returning: false)
      #expect(value == .stopped && !bounce.isHolding)
    }
    var coasting = MomentumLatch()
    _ = coasting.poll(decelerating: true, tracking: false)
    coasting.beginClosing()
    do {
      let value = coasting.poll(decelerating: false, tracking: false, returning: true)
      #expect(value == nil && coasting.holdsStructure, "the momentum's end released while the band closed")
    }
    do {
      let value = coasting.poll(decelerating: false, tracking: false, returning: false)
      #expect(value == .stopped && !coasting.isHolding)
    }
  }

  /// A closing band whose return's end is never reported (the list taken out of its window, the app sent to the
  /// background) ends once the list has rested `closingSettlePolls` polls in a row: no finger, no deceleration, its
  /// offset unchanged. A frame of UIKit's return moves the offset, and a finger or a deceleration means the list is
  /// not resting: each starts the count again.
  @Test func aClosingBandEndsOnceTheListRestedLongEnoughWithoutItsReturnsEnd() {
    let bound = MomentumLatch.closingSettlePolls
    var latch = MomentumLatch()
    latch.beginClosing()
    // UIKit's return: the offset moves in every frame.
    for frame in 0..<(bound * 2) {
      let value = latch.poll(decelerating: false, tracking: false, returning: true, offset: -176 + Double(frame) / 3)
      #expect(value == nil, "released while the return moved the list, frame \(frame)")
    }
    // Resting one poll short of the bound, then a deceleration or a finger: the count starts again (each poll counts
    // the offset unchanged since the poll before).
    for (decelerating, tracking) in [(true, false), (false, true)] {
      for _ in 0..<(bound - 1) {
        _ = latch.poll(decelerating: false, tracking: false, returning: true, offset: -116)
      }
      let value = latch.poll(decelerating: decelerating, tracking: tracking, returning: true, offset: -116)
      #expect(
        value == nil && latch.isClosing, "released with the list decelerating \(decelerating) or touched \(tracking)")
    }
    for poll in 1..<bound {
      let value = latch.poll(decelerating: false, tracking: false, returning: true, offset: -116)
      #expect(value == nil, "released before the bound, poll \(poll)")
    }
    let value = latch.poll(decelerating: false, tracking: false, returning: true, offset: -116)
    #expect(value == .stopped && !latch.isHolding && latch.heldRows.isEmpty)
    latch.beginClosing()
    let again = latch.poll(decelerating: false, tracking: false, returning: true, offset: -116)
    #expect(again == nil && latch.isClosing, "a new closing kept the last one's count")
  }
}
