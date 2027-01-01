import Testing
import UIKit

@testable import Astrenza

/// A finger that rested on a button under a post is no tap, also when the app was too busy to open the menu meanwhile
/// (docs/spec.md, "Long press").
@MainActor @Suite(.hangCap)
struct RowPressTests {
  private final class Finger: UITouch {
    override var phase: UITouch.Phase { .ended }
  }

  private final class Press: UIEvent {
    var time = 100.0
    var fingers: Set<UITouch>? = [Finger()]
    override var type: UIEvent.EventType { .touches }
    override var timestamp: TimeInterval { time }
    override var allTouches: Set<UITouch>? { fingers }
  }

  @Test func onlyAShortPressOnAListIsATap() {
    let press = Press()
    let sign = TouchSign.SignView(frame: CGRect(x: 0, y: 0, width: 10, height: 10))
    sign.touched = { RowPress.begins($0) }
    let lists = [TimelineCollectionView(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout()), sign]
    for list in lists {
      (press.time, press.fingers) = (press.time + 10, [Finger()])
      _ = list.hitTest(.zero, with: press)
      press.time += 0.3
      #expect(!RowPress.wasLong)
      press.time += 0.2
      #expect(RowPress.wasLong)
      // VoiceOver presses a button without a finger, however long after the last one.
      press.fingers = nil
      #expect(!RowPress.wasLong)
    }
  }
}
