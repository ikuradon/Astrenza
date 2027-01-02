import UIKit

/// How long the finger lay on a row's button. When the main thread is busy while a finger rests on one, iOS hears of the
/// press and of its end at once, takes it for a tap however long it was, and opens no menu: a long press on a reaction
/// would publish it. So every button of a row that sends something asks here first.
@MainActor
enum RowPress {
  /// From here on a press is a long one, as for the composer's tools.
  static let limit = 0.4
  /// UIKit tells one and the same object of every touch.
  private static weak var event: UIEvent?
  private static var began = 0.0

  /// A finger comes down on a list: `event` is what the list was asked with.
  static func begins(_ event: UIEvent?) {
    // A drag asks as well.
    guard let event, event.type == .touches else { return }
    (self.event, began) = (event, event.timestamp)
  }

  /// The press that ends just now was a long one. Never so for what presses a button without a finger, as VoiceOver
  /// does.
  static var wasLong: Bool {
    guard let event, event.allTouches?.contains(where: { $0.phase == .ended }) == true else { return false }
    return event.timestamp - began >= limit
  }
}
