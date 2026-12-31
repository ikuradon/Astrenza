import AstrenzaCore
import RelayCore

/// A relay session as the sync machine sees it; the shell passes it whenever it changes.
public struct RelayStatus: Hashable, Sendable {
  public enum Link: Hashable, Sendable {
    case idle
    case connecting
    case open
    case waiting
    case offline
    case background
    case closedForGood
  }

  public var link: Link
  /// An AUTH question is open for this relay (S3a): nothing there can complete meanwhile.
  public var authQuestionOpen: Bool
  public var limits: EffectiveLimits
  public var learned: LearnedLimits
  /// Failed connection attempts and drops since the last healthy connection (RelayCore's `Connection.failures`).
  public var failures: Int
  /// Why nobody connects to the relay now, and until when.
  public var hold: ConnectionHold?

  public init(
    link: Link, authQuestionOpen: Bool = false, limits: EffectiveLimits, learned: LearnedLimits, failures: Int = 0,
    hold: ConnectionHold? = nil
  ) {
    self.link = link
    self.authQuestionOpen = authQuestionOpen
    self.limits = limits
    self.learned = learned
    self.failures = failures
    self.hold = hold
  }

  /// The status of a RelayCore session.
  public init(_ session: RelaySession) {
    let link: Link =
      switch session.connection.phase {
      case .idle: .idle
      case .connecting: .connecting
      case .open: .open
      case .waiting: .waiting
      case .offline: .offline
      case .background: .background
      case .closedForGood: .closedForGood
      }
    self.init(
      link: link, authQuestionOpen: session.readsWaitForAnswer, limits: session.requests.limits,
      learned: session.requests.learned, failures: session.connection.failures, hold: session.connection.hold)
  }
}
