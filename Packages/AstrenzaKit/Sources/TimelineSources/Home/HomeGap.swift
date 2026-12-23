import Foundation
import TimelineRows

/// A gap row of the home timeline (decision 0002, UX-3 "Gap load"): a range of the window some relay has not given
/// yet (the sync's gaps), shown at the oldest end of its range, so the posts of the range already stored sit above it
/// and the posts a load brings land above it too. Tapping it loads the range from the end the tap asks for; it stays
/// below what the load brought while more remains.
public struct HomeGap: Hashable, Sendable {
  public enum Load: Hashable, Sendable {
    case idle
    case loading
    /// The last load failed or stalled: tappable again, with a short reason.
    case failed(String)
    /// The load closed the gap, and the row waits to leave (it is the last row: leaving now would shorten the list
    /// under the reader).
    case loaded
    /// The gap is gone because the sync lists its authors as unreachable (their relays are all down), this many of
    /// them, and the row waits to leave: their posts can't be loaded right now.
    case unreachable(Int)
    /// The same in a hashtag's timeline, which is read from relays and not from people: this many of the account's.
    case relaysUnreachable(Int)

    /// "Posts from 2 people can't be loaded right now": the row leaves because their relays are all down. In a hashtag's
    /// timeline it counts relays. `nil`: the row says something else.
    public var unreachableLabel: String? {
      switch self {
      case .unreachable(1): String(localized: "Posts from 1 person can't be loaded right now")
      case .unreachable(let people): String(localized: "Posts from \(people) people can't be loaded right now")
      case .relaysUnreachable(1): String(localized: "Posts from 1 of your relays can't be loaded right now")
      case .relaysUnreachable(let relays):
        String(localized: "Posts from \(relays) of your relays can't be loaded right now")
      case .idle, .loading, .failed, .loaded: nil
      }
    }
  }

  /// The missing range, in Unix seconds.
  public internal(set) var range: ClosedRange<Int64>
  public internal(set) var load = Load.idle

  /// The row's id: by the oldest end of its range, which a load from the newer side does not move, and the row's
  /// generation. A row an older-end scan fill moves among its posts leaves its place and comes back there in the same
  /// batch under the next generation: a batch never removes and inserts one id, which the list's batch update and its
  /// height cache rely on.
  public static func rowID(lowerBound: Int64, generation: Int = 0) -> TimelineRowID {
    TimelineRowID(generation == 0 ? "gap-\(lowerBound)" : "gap-\(lowerBound)~\(generation)")
  }

  /// The lower bound of a gap row's id (`nil` for any other row).
  public static func lowerBound(of id: TimelineRowID) -> Int64? {
    guard id.rawValue.hasPrefix("gap-") else { return nil }
    return Int64(id.rawValue.dropFirst(4).prefix { $0 != "~" })
  }

  /// "Load posts from 12:10 to 13:40" in the reader's locale and time zone; the date shows when the range does not end
  /// today or spans days.
  public static func label(_ range: ClosedRange<Int64>, now: Date = Date(), calendar: Calendar = .current) -> String {
    let from = Date(timeIntervalSince1970: TimeInterval(range.lowerBound))
    let to = Date(timeIntervalSince1970: TimeInterval(range.upperBound))
    let sameDay = calendar.isDate(from, inSameDayAs: to) && calendar.isDate(to, inSameDayAs: now)
    let style: Date.FormatStyle = sameDay ? .dateTime.hour().minute() : .dateTime.month().day().hour().minute()
    return String(localized: "Load posts from \(from.formatted(style)) to \(to.formatted(style))")
  }
}
