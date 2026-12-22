import Foundation

/// The last row of a list: what loading older posts is doing now. A fixed height whatever it says, so no change of it
/// moves a row.
public enum TimelineEnd: Hashable, Sendable {
  /// Older posts load by themselves as the reader comes near.
  case loading
  /// Older posts load on a tap (Home on mobile data, a list whose last loads brought nothing it shows).
  case more
  /// Loading stopped, with the reason; a tap tries again.
  case failed(String)
  /// A long stretch down to this second held no post; a tap looks further back. `partly`: some relays did not answer
  /// for all of it.
  case quiet(downTo: Int64, partly: Bool)
  /// Nothing older was found; a tap looks again.
  case exhausted

  public var isTappable: Bool { self != .loading }

  public var label: String {
    switch self {
    case .loading: String(localized: "Loading posts…")
    case .more, .failed: String(localized: "Load older posts")
    case .quiet(let second, _):
      String(
        localized:
          "No posts found back to \(Date(timeIntervalSince1970: Double(second)).formatted(date: .abbreviated, time: .shortened))"
      )
    case .exhausted: String(localized: "No older posts found")
    }
  }

  /// The line under the label; `nil` leaves it blank.
  public var reason: String? {
    switch self {
    case .failed(let reason): reason
    case .quiet(_, partly: true): String(localized: "Some relays did not answer. Tap to look further back.")
    case .quiet(_, partly: false): String(localized: "Tap to look further back.")
    case .loading, .more, .exhausted: nil
    }
  }
}
