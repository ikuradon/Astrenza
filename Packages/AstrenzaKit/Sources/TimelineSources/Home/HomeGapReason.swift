import Foundation
import HomeTimeline
import RelayCore
import SyncCore

/// Why a gap row's load failed, in a few words (UX-3).
public enum HomeGapReason {
  public static func text(_ stop: RangeStop) -> String { text(failure(stop)) }

  /// The failure a stop shows (the real-data replay's recorder maps stops the same way).
  static func failure(_ stop: RangeStop) -> HomeGapFailure {
    switch stop {
    case .paused(.networkPathDown): .noConnection
    case .paused(.background): .background
    case .stalled(.unreachable): .unreachable
    case .stalled(.silent), .timeLimit: .silent
    case .stalled(.auth): .auth
    case .stalled(.refused), .cannotServe: .refused
    case .stalled(.saturatedSecond): .saturated
    case .stalled(.relayHasMore), .stalled(.pageBudget), .stalled(.limitsChanged), .replanned,
      .backfillStopped:
      .incomplete
    }
  }

  public static func text(_ failure: HomeGapFailure) -> String {
    switch failure {
    case .noConnection: String(localized: "No connection")
    case .background: String(localized: "Paused in the background")
    case .unreachable: String(localized: "A relay could not be reached")
    case .silent: String(localized: "A relay did not answer in time")
    case .auth: String(localized: "A relay asks to sign in")
    case .refused: String(localized: "A relay refused to send them")
    case .saturated: String(localized: "Too many posts at one time to load")
    case .incomplete: String(localized: "Could not load all of them")
    }
  }
}
