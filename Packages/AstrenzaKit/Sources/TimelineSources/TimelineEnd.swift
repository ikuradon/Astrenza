import Foundation

/// What there is to say of the people a timeline shows.
public enum PeopleNote: Hashable, Sendable {
  /// Someone's Home whose follow list no relay had yet: their own posts show.
  case missesFollowList
  /// A list of people no relay had yet.
  case missesList
  /// A list that names nobody; `hiding`: it has a part only its owner can open.
  case namesNobody(hiding: Bool)
  /// A list with such a part beside the people shown.
  case hidesPeople
}

/// The last row of a list: what loading older posts is doing now. A fixed height whatever it says, so no change of it
/// moves a row.
public enum TimelineEnd: Hashable, Sendable {
  /// Older posts load by themselves as the reader comes near.
  case loading
  /// They load by themselves, and some relays did not answer for the posts just above.
  case loadingPartly
  /// The people the timeline shows are not all it is about: the posts of those known load, or load on a tap.
  case people(PeopleNote, loading: Bool)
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
  public var isLoading: Bool {
    if case .people(_, loading: true) = self { true } else { [.loading, .loadingPartly].contains(self) }
  }

  public var label: String {
    switch self {
    case .people(.namesNobody, _): String(localized: "This list shows nobody")
    case .loading, .loadingPartly, .people(_, loading: true): String(localized: "Loading posts…")
    case .more, .failed, .people(_, loading: false): String(localized: "Load older posts")
    case .quiet(let second, _):
      String(
        localized:
          "No posts found back to \(Date(timeIntervalSince1970: Double(second)).formatted(date: .abbreviated, time: .shortened))"
      )
    case .exhausted: String(localized: "No older posts found")
    }
  }

  public static var partlyReason: String { String(localized: "Some relays did not answer") }

  /// The line under the label; `nil` leaves it blank.
  public var reason: String? {
    switch self {
    case .failed(let reason): reason
    case .loadingPartly: Self.partlyReason
    case .people(.missesFollowList, _): String(localized: "This person’s follow list was not found yet")
    case .people(.missesList, _): String(localized: "This list was not found yet")
    case .people(.namesNobody(hiding: false), _): String(localized: "Posts come once somebody is on it")
    case .people(.namesNobody(hiding: true), _), .people(.hidesPeople, _):
      String(localized: "Private people on this list are not shown")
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
    case .loading, .loadingPartly, .people, .failed: return reason
    }
  }
}
