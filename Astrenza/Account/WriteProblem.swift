import Compose
import Foundation
import Pictures
import RelayCore
import SignerCore
import SyncCore

/// Why something was not written, in the words the user reads. Nothing here ever holds the text or the key.
enum WriteProblem: Error, Hashable {
  case readOnly
  case refused(ComposeRefusal)
  /// The key could not be read, or the signature is not what was asked for.
  case notSigned
  /// The remote signer gave no signature that counts.
  case signer(SignerFailure)
  case noWriteRelays
  /// The post is not on this device any more, or the new one could not be stored.
  case notStored
  case notReady
  /// Too few of the account's relays said what its newest profile, follow list or relay list is; those that did not
  /// answer.
  case newestUnknown(AccountRecord, silent: [RelayURL])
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
  /// The signer allowed the upload so late, twice, that the permission was about to end.
  case permissionLate
  /// A zap whose sheet was closed meanwhile, also one that was paid.
  case zap(ZapNews)

  /// Settings hold what is missing: the key, or relays that answer.
  var isForSettings: Bool {
    switch self {
    case .readOnly, .noWriteRelays, .signer(.otherAccount), .signer(.notListed): true
    case .newestUnknown(let record, let silent): record != .relays && !silent.isEmpty
    default: false
    }
  }

  var title: String {
    switch self {
    case .readOnly: "Read-only account"
    case .zap(let news): news.title
    default: "Nothing was sent"
    }
  }

  var message: String {
    switch self {
    case .readOnly: "This account is read-only. Add its private key or connect a signer in Settings to write."
    case .refused(let refusal): Self.message(refusal)
    case .notSigned: "This could not be signed. Unlock the device and try again."
    case .signer(let failure): failure.message
    case .noWriteRelays:
      "No relay list of this account was found, so there is no relay to send this to. Add one in Settings, under Your "
        + "relays."
    case .notStored: "This could not be saved on the device. Nothing was sent."
    case .notReady: "The app is still busy with this account. Try again in a moment."
    case .newestUnknown(let record, let silent):
      "Your relays did not say what your newest \(Self.name(record)) is, so it was not changed."
        + Self.noAnswer(from: silent) + " Try again later"
        + (isForSettings ? ", or change your relays in Settings, under Your relays, if they are gone." : ".")
    case .picture(let problem): problem.message
    case .pictureNotKept: "There is no room on this device to keep the picture. It was left out."
    case .pictureGone: "A picture is not on this device any more. Remove it and add it again."
    case .pictureServerUnknown: "Your relays did not say which server your pictures go to. Try again."
    case .pictureServerChanged(let name):
      "Your pictures go to \(name) now. Tap Post again to send them there."
    case .notUploaded(let problem, let server): problem.message(server) + " Nothing was posted."
    case .permissionLate: "Your signer took too long to allow the upload. Nothing was posted. Try again."
    case .zap(let news): news.message
    }
  }

  private static func name(_ record: AccountRecord) -> String {
    switch record {
    case .profile: "profile"
    case .follows: "follow list"
    case .relays: "relay list"
    case .messageRelays: "list of message relays"
    }
  }

  /// The first three, so that the user can see which relay is down.
  private static func noAnswer(from silent: [RelayURL]) -> String {
    guard !silent.isEmpty else { return "" }
    let further = silent.count > 3 ? " and \(silent.count - 3) more" : ""
    return " No answer from " + silent.prefix(3).map(\.shownHost).joined(separator: ", ") + further + "."
  }

  private static func message(_ refusal: ComposeRefusal) -> String {
    switch refusal {
    case .empty: "There is no text to post."
    case .containsPrivateKey: "The text or a description contains a private key. It was not posted."
    case .tooLong: "The text is too long to post."
    case .unsupportedKind: "This kind of post cannot be answered yet."
    case .protected: "Its author does not allow this post to be reposted."
    case .notOwnEvent: "Only your own posts can be deleted."
    case .unreadableProfile:
      "Your newest profile could not be read, so it was not changed: what other apps keep in it would be lost."
    case .noWriteRelay: "At least one relay must be for writing, or you could not post. The relays were not saved."
    case .noReadRelay:
      "At least one relay must be for reading, or nobody could reach you. The relays were not saved."
    case .noMessageRelay: "At least one relay must take your messages. The relays were not saved."
    }
  }
}

extension RelayURL {
  /// The relay's host, or its whole address when it has none to read.
  var shownHost: String { Self.displayForm(of: URL(string: string)?.host() ?? string) }
}
