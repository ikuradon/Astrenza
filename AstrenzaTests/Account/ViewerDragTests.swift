import CoreGraphics
import Testing

@testable import Astrenza

/// What a finger does in the full-screen viewer (docs/spec.md, "A post in a list").
struct ViewerDragTests {
  private static func drag(
    _ x: CGFloat, _ y: CGFloat, isEnlarged: Bool = false, hasPages: Bool = false, hasTime: Bool = false
  ) -> ViewerDrag? {
    ViewerDrag(towards: CGPoint(x: x, y: y), isEnlarged: isEnlarged, hasPages: hasPages, hasTime: hasTime)
  }

  @Test func upOrDownClosesAndSidewaysIsForThePagesOrTheTimeOfAVideoAlone() {
    for y in [-10.0, 10] {
      #expect(Self.drag(6, y) == .close)
      #expect(Self.drag(6, y, hasPages: true, hasTime: true) == .close)
      // An enlarged picture moves with the finger.
      #expect(Self.drag(0, y, isEnlarged: true) == nil)
    }
    for x in [-10.0, 10] {
      #expect(Self.drag(x, 6, hasTime: true) == .time)
      #expect(Self.drag(x, 6, hasPages: true, hasTime: true) == nil)
      #expect(Self.drag(x, 6) == nil)
    }
  }

  @Test func theViewerClosesAfterAFarOrFastDragThatDoesNotTurnBack() {
    let height: CGFloat = 874
    for side in [-1.0, 1] {
      #expect(ViewerDrag.closes(after: side * 200, speed: 0, height: height))
      #expect(ViewerDrag.closes(after: side * 60, speed: side * 1_200, height: height))
      #expect(!ViewerDrag.closes(after: side * 60, speed: 0, height: height))
      // A twitch, and a finger on its way back.
      #expect(!ViewerDrag.closes(after: side * 12, speed: side * 1_200, height: height))
      #expect(!ViewerDrag.closes(after: side * 300, speed: side * -400, height: height))
    }
  }

  @Test func aDragAcrossTheScreenIsAShortVideosLengthAndAMinuteAndAHalfOfALongOne() {
    #expect(ViewerDrag.seconds(for: 200, width: 400, length: 20) == 10)
    #expect(ViewerDrag.seconds(for: -100, width: 400, length: 20) == -5)
    #expect(ViewerDrag.seconds(for: 400, width: 400, length: 7_200) == 90)
  }
}
