import Foundation

/// The last row of a list: what loading older posts is doing now. A fixed height whatever it says, so no change of it
/// moves a row.
public enum TimelineEnd: Hashable, Sendable {
  /// Older posts load by themselves as the reader comes near.
  case loading
  /// They load by themselves, and some relays did not answer for the posts just above.
  case loadingPartly
  /// Someone's Home whose follow list no relay had yet: their own posts load, or load on a tap.
  case peopleUnknown(loading: Bool)
  /// Older posts load on a tap (Home on mobile data, a list whose last loads brought nothing it shows).
  case more
  /// Loading stopped, with the reason; a tap tries again.
  case failed(String)
  /// A long stretch down to this second held no post; a tap looks further back. `partly`: some relays did not answer
  /// for all of it.
  case quiet(downTo: Int64, partly: Bool)
  /// Nothing older was found; a tap looks again.
  case exhausted

  public var isTappable: Bool { !isLoading }
  public var isLoading: Bool { [.loading, .loadingPartly, .peopleUnknown(loading: true)].contains(self) }

  public var label: String {
    switch self {
    case .loading, .loadingPartly, .peopleUnknown(loading: true): String(localized: "Loading posts…")
    case .more, .failed, .peopleUnknown(loading: false): String(localized: "Load older posts")
    case .quiet(let second, _):
      String(
        localized:
          "No posts found back to \(Date(timeIntervalSince1970: Double(second)).formatted(date: .abbreviated, time: .shortened))"
      )
    case .exhausted: String(localized: "No older posts found")
    }
  }

  static var partlyReason: String { String(localized: "Some relays did not answer") }

  /// The line under the label; `nil` leaves it blank.
  public var reason: String? {
    switch self {
    case .failed(let reason): reason
    case .loadingPartly: Self.partlyReason
    case .peopleUnknown: String(localized: "This person’s follow list was not found yet")
    case .quiet(_, partly: true): String(localized: "Some relays did not answer. Tap to look further back.")
    case .quiet(_, partly: false): String(localized: "Tap to look further back.")
    case .loading, .more, .exhausted: nil
    }
  }

  /// The line under the label in a timeline with a condition: where it says how far no post was found, or that a tap
  /// goes on, it says which posts it is about.
  public func reason(narrowedTo condition: String?) -> String? {
    switch self {
    case .more, .quiet, .exhausted:
      let narrowed = condition.map { String(localized: "Narrowed to: \($0)") }
      guard let reason, let narrowed else { return reason ?? narrowed }
      return String(localized: "\(reason) \(narrowed)")
    case .loading, .loadingPartly, .peopleUnknown, .failed: return reason
    }
  }
}
