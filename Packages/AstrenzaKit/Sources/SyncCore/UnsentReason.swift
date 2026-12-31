import NostrKit
import RelayCore

/// Why a relay did not take an event that was sent to it. The outbox keeps it as words, a relay's or the app's own. The
/// app's become a case, which a screen says in the user's language; only a relay's are shown as they are.
public enum UnsentReason: Hashable, Sendable {
  /// It wants AUTH, and the account has nothing to sign with.
  case noSigner
  /// It wants AUTH, and the user does not allow it there.
  case authNotAllowed
  /// It did not take the account's AUTH, in its own words, which may be none.
  case authRefused(String)
  /// The AUTH came to no end.
  case authFailed
  case notReached
  case noAnswer
  /// It takes no more events for the moment.
  case limited
  /// The relay's own words.
  case said(String)

  public init(_ words: String) {
    let reason = RelayReason(words)
    guard reason.prefix != .rateLimited else {
      self = .limited
      return
    }
    guard [.authRequired, .error].contains(reason.prefix) else {
      self = .said(words)
      return
    }
    switch reason.message {
    case AuthMachine.needsSigner: self = .noSigner
    case AuthMachine.declined, AuthMachine.notPermitted, AuthMachine.noLongerPermitted: self = .authNotAllowed
    case AuthMachine.timedOut, AuthMachine.failedHere, AuthMachine.signedTooOften: self = .authFailed
    case RequestMachine.unreachedWords, RequestMachine.closedForGoodWords: self = .notReached
    case RequestMachine.unansweredWords, RequestMachine.cutOffWords: self = .noAnswer
    case let message where message.hasPrefix(AuthMachine.signingFailed): self = .authFailed
    case let message where message.hasPrefix(AuthMachine.refusedByRelay):
      self = .authRefused(String(message.dropFirst(AuthMachine.refusedByRelay.count)))
    default: self = .said(words)
    }
  }
}
