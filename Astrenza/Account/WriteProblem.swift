import Compose

/// Why something was not written, in the words the user reads. Nothing here ever holds the text or the key.
enum WriteProblem: Error, Hashable {
  case readOnly
  case refused(ComposeRefusal)
  /// The key could not be read, or the signature is not what was asked for.
  case notSigned
  case noWriteRelays
  /// The post is not on this device any more, or the new one could not be stored.
  case notStored
  case notReady
  /// Too few of the account's relays said what its newest follow list is.
  case followListUnknown

  var title: String { self == .readOnly ? "Read-only account" : "Nothing was sent" }

  var message: String {
    switch self {
    case .readOnly: "This account is read-only. Add its private key in Settings to write."
    case .refused(let refusal): Self.message(refusal)
    case .notSigned: "The post could not be signed. Unlock the device and try again."
    case .noWriteRelays: "The account's own relay list was not found, so there is no relay to post to."
    case .notStored: "This could not be saved on the device. Nothing was sent."
    case .notReady: "The app is still busy with this account. Try again in a moment."
    case .followListUnknown:
      "Your relays did not say what your newest follow list is, so it was not changed. Try again later."
    }
  }

  private static func message(_ refusal: ComposeRefusal) -> String {
    switch refusal {
    case .empty: "There is no text to post."
    case .containsPrivateKey: "The text contains a private key. It was not posted."
    case .tooLong: "The text is too long to post."
    case .unsupportedKind: "This kind of post cannot be answered yet."
    case .protected: "Its author does not allow this post to be reposted."
    case .notOwnEvent: "Only your own posts can be deleted."
    }
  }
}
