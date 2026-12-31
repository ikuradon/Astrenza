import Foundation
import SyncCore

extension UnsentReason {
  /// Under a post or a message that did not go out: a sentence of the app's, or the relay's own words on one line.
  @MainActor var text: String {
    switch self {
    case .noSigner:
      String(localized: "The relay wants you to sign in, and this account has no key or signer here.")
    case .authNotAllowed:
      String(localized: "The relay wants you to sign in, which is not allowed for it.")
    case .authRefused(let words) where words.isEmpty:
      String(localized: "The relay did not accept your sign-in.")
    case .authRefused(let words):
      String(localized: "The relay did not accept your sign-in: \(NotSentSection.line(words))")
    case .authFailed: String(localized: "Signing in to the relay did not work.")
    case .notReached: String(localized: "The relay could not be reached.")
    case .noAnswer: String(localized: "The relay did not answer.")
    case .limited: String(localized: "The relay takes no more for the moment.")
    case .said(let words): NotSentSection.line(words)
    }
  }
}
