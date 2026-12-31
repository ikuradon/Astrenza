import NostrKit
import StoreCore

extension TimelineCursor {
  /// The place right above everything of `second`, and the one right below it.
  public static func above(second: Int64) -> TimelineCursor { TimelineCursor(createdAt: second, id: edge("0")) }
  public static func below(second: Int64) -> TimelineCursor { TimelineCursor(createdAt: second, id: edge("f")) }

  private static func edge(_ digit: String) -> EventID {
    guard let id = EventID(hex: String(repeating: digit, count: 64)) else { preconditionFailure("an event id's edge") }
    return id
  }
}
