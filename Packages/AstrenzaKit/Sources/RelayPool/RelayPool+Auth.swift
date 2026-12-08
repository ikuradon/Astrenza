import NostrKit
import RelayCore

// AUTH commands. Without a signer (every account in M2b) a signing request fails at once; the session then reports
// the relay as a route that cannot serve the account.
extension RelayPool {
  func authCommand(_ command: SessionCommand, key: SessionKey, incarnation: Int) {
    switch command {
    case .signAuth(let request):
      feed(.authSigningFailed(request.attempt, "no signer for this account"), to: key, incarnation: incarnation)
    case .rememberAuthAnswer(_, let answer): emit(.authAnswerRemembered(key, answer))
    case .routeCannotServe(_, let reason): emit(.routeCannotServe(key, reason: reason))
    case .authenticated: emit(.authenticated(key))
    default: break
    }
  }
}

/// Signs AUTH events for one account. Internal on purpose (decision 0002, "M3 entry blockers for signing").
protocol AuthEventSigning: Sendable {
  var publicKey: PublicKey { get }
  func signAuth(_ template: AuthTemplate) async throws -> Event
}

/// The AUTH questions on screen.
struct AuthQuestionBook {
  func removeAll(session: SessionKey) -> [AuthQuestionID] { [] }
}
