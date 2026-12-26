import Foundation
import RemoteSigner
import SignerCore

/// What is wrong with the account or was not saved, in a few words: on the row where it is mended, and on the account's
/// row on the first page.
extension SettingsModel {
  private static var notSaved: String {
    String(localized: "Not saved", comment: "Settings were changed, not saved yet")
  }

  var signingNotice: String? {
    let writer = session.writer
    guard writer.signing == .remote, case .fails(let failure) = writer.remote.condition else { return nil }
    return failure.line
  }

  var ownRelaysNotice: String? {
    if ownRelays.isEdited { return Self.notSaved }
    return hasNoRelayList ? String(localized: "No relay list was found") : nil
  }

  var messageRelaysNotice: String? { messageRelays.isEdited ? Self.notSaved : nil }
  var readingNotice: String? { hasChanges ? Self.notSaved : nil }
  var pictureServerNotice: String? { pictureServer.isEdited ? Self.notSaved : nil }

  /// All of them, each once.
  var notices: [String] {
    let all = [
      signingNotice, session.mediaServer.trouble.map { String(localized: $0.line) }, ownRelaysNotice,
      messageRelaysNotice, readingNotice, pictureServerNotice,
    ]
    return all.compactMap(\.self).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
  }
}

extension SignerFailure {
  /// In a few words, for a row. `message` says it in full.
  fileprivate var line: String {
    switch self {
    case .unreachable: String(localized: "Your signer cannot be reached")
    case .otherAccount: String(localized: "Your signer signs for another account")
    case .refused, .wrongAnswer, .unusablePage, .declined, .addressNotTaken, .notListed:
      String(localized: "Your signer does not sign")
    case .notRunning, .notTaken, .silent, .tooLong, .ended: String(localized: "Your signer does not answer")
    }
  }
}
