import Compose
import Pictures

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
  /// A picture was not added to the post, or not kept with its draft.
  case picture(PictureProblem)
  case pictureNotKept
  /// Its file is not on this device any more.
  case pictureGone
  /// No relay said whether the account has a list of picture servers of its own.
  case pictureServerUnknown
  /// The pictures would go to another server than the composer said. It says so now, and the next tap means that one.
  case pictureServerChanged(to: String)
  /// A picture did not reach the server, so nothing was posted.
  case notUploaded(PictureUploadProblem, server: String)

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
    case .picture(let problem): problem.message
    case .pictureNotKept: "There is no room on this device to keep the picture. It was left out."
    case .pictureGone: "A picture is not on this device any more. Remove it and add it again."
    case .pictureServerUnknown: "Your relays did not say which picture server you use. Try again."
    case .pictureServerChanged(let name):
      "Your pictures go to \(name) now. Tap Post again to send them there."
    case .notUploaded(let problem, let server): problem.message(server) + " Nothing was posted."
    }
  }

  private static func message(_ refusal: ComposeRefusal) -> String {
    switch refusal {
    case .empty: "There is no text to post."
    case .containsPrivateKey: "The text or a description contains a private key. It was not posted."
    case .tooLong: "The text is too long to post."
    case .unsupportedKind: "This kind of post cannot be answered yet."
    case .protected: "Its author does not allow this post to be reposted."
    case .notOwnEvent: "Only your own posts can be deleted."
    }
  }
}
