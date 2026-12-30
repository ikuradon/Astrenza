import SyncCore
import Testing

/// Why a post did not go out, from the words the outbox kept, also those an earlier version of the app wrote.
@Suite struct UnsentReasonTests {
  @Test(arguments: [
    ("auth-required: AUTH needs a signer", UnsentReason.noSigner),
    ("auth-required: AUTH declined by the user", .authNotAllowed),
    ("auth-required: AUTH not permitted for this relay", .authNotAllowed),
    ("auth-required: AUTH no longer permitted", .authNotAllowed),
    ("auth-required: AUTH refused: restricted: members only", .authRefused("restricted: members only")),
    ("error: AUTH refused: ", .authRefused("")),
    ("auth-required: AUTH failed on this connection", .authFailed),
    ("error: AUTH timed out", .authFailed),
    ("error: AUTH re-signed too often on this connection", .authFailed),
    ("error: signing failed: not now", .authFailed),
    ("error: the relay could not be reached", .notReached),
    ("error: relay closed for good", .notReached),
    ("error: the relay did not answer", .noAnswer),
    ("error: the connection closed before the relay answered", .noAnswer),
    ("rate-limited: slow down", .limited),
    ("rate-limit: you note too much", .limited),
  ])
  func theAppsOwnWordsBecomeAReason(words: String, reason: UnsentReason) {
    #expect(UnsentReason(words) == reason)
  }

  @Test(arguments: [
    "blocked: members only", "auth-required: we only take posts of members", "error: disk full", "no", "",
    "blocked: the relay did not answer",
  ])
  func aRelaysWordsStayAsTheyAre(words: String) {
    #expect(UnsentReason(words) == .said(words))
  }
}
