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
  /// The post that is answered, quoted, reposted or reacted to is not on this device any more.
  case postGone
  /// What was written could not be stored.
  case notStored
  case notReady
  /// The account a composer was to post from cannot be opened, or cannot sign any more. It posts from this one.
  case accountNotReady(instead: String)
  /// Too few of the account's relays said what its newest profile, follow list or relay list is; those that did not
  /// answer.
  case newestUnknown(AccountRecord, silent: [RelayURL])
  /// The same of one of its lists of people.
  case listUnknown(silent: [RelayURL])
  /// No relay has the list, or it was deleted with another app.
  case listGone
  /// A picture was not added to the post, or not kept with its draft.
  case picture(PictureProblem)
  case pictureNotKept
  /// The store did not take what is written: it is there only while the app runs.
  case draftNotKept
  /// The new post was not put aside, and stays where it is.
  case noRoomForDraft
  /// More were picked than a post takes.
  case tooManyPictures
  /// What was copied is neither a picture nor a text.
  case notPasted
  case cameraDenied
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
  /// So many posts of a thread are out, and the next one is not.
  indirect case threadStopped(sent: Int, WriteProblem)
  /// A zap whose sheet was closed meanwhile, also one that was paid.
  case zap(ZapNews)

  /// The page of the settings that holds what is missing: the key, relays that answer, or what is known of a payment.
  var settingsPage: SettingsPage? {
    switch self {
    case .readOnly, .signer(.otherAccount), .signer(.notListed): .signing
    case .noWriteRelays: .ownRelays
    case .newestUnknown(let record, let silent): record != .relays && !silent.isEmpty ? .ownRelays : nil
    case .listUnknown(let silent): silent.isEmpty ? nil : .ownRelays
    case .zap(let news): if case .unknown = news.end { .zaps } else { nil }
    default: nil
    }
  }

  var title: String {
    switch self {
    case .readOnly: String(localized: "Read-only account")
    case .zap(let news): news.title
    case .draftNotKept: String(localized: "The draft was not saved")
    default: String(localized: "Nothing was sent")
    }
  }

  var message: String {
    switch self {
    case .readOnly:
      String(
        localized: """
          This account is read-only. To write, add its private key or connect a signer in Settings, under Private key \
          or signer.
          """)
    case .refused(let refusal): Self.message(refusal)
    case .notSigned: String(localized: "This could not be signed. Unlock the device and try again.")
    case .signer(let failure): failure.message
    case .noWriteRelays:
      String(
        localized: """
          No relay list of this account was found, so there is no relay to send this to. Add one in Settings, under \
          Your relays on the account's page.
          """)
    case .postGone:
      String(localized: "The post it is about is not on this device any more. Nothing was sent.")
    case .notStored: String(localized: "This could not be saved on the device. Nothing was sent.")
    case .notReady: String(localized: "The app is still busy with this account. Try again in a moment.")
    case .accountNotReady(let name):
      String(localized: "The account you chose cannot post at the moment. This goes out from \(name).")
    case .newestUnknown(let record, let silent): notChanged(Self.notChanged(record), silent)
    case .listUnknown(let silent):
      notChanged(
        String(localized: "Your relays did not say what the newest version of this list is, so it was not changed."),
        silent)
    case .listGone: String(localized: "Your relays do not have this list any more. It was not changed.")
    case .picture(let problem): problem.message
    case .pictureNotKept: String(localized: "There is no room on this device to keep the picture. It was left out.")
    case .draftNotKept:
      String(
        localized: """
          There is not enough room on this device to save the draft. Make some room, or what you wrote will be lost.
          """)
    case .noRoomForDraft: String(localized: "There is not enough room on this device for another draft.")
    case .tooManyPictures:
      String(localized: "A post takes up to \(ComposerPictures.limit) pictures. The others were left out.")
    case .notPasted: String(localized: "Only pictures and text can be pasted into a post.")
    case .cameraDenied:
      String(
        localized: """
          Astrenza may not use the camera. You can allow it in the Settings app, under \(AppMetadata.nameOnThePhone).
          """, comment: "%@ is the app's name as the Settings app lists it")
    case .pictureGone: String(localized: "A picture is not on this device any more. Remove it and add it again.")
    case .pictureServerUnknown:
      String(localized: "Your relays did not say which server your pictures go to. Try again.")
    case .pictureServerChanged(let name):
      String(localized: "Your pictures go to \(name) now. Tap Post again to send them there.")
    case .notUploaded(let problem, let server):
      Sentences.joined(problem.message(server), String(localized: "Nothing was posted."))
    case .permissionLate:
      String(localized: "Your signer took too long to allow the upload. Nothing was posted. Try again.")
    case .threadStopped(let sent, let problem):
      Sentences.joined(
        String(localized: "\(sent) posts of the thread are out. The rest stays here as a draft."),
        // Its own sentence says that nothing was sent.
        problem == .notStored
          ? String(localized: "The next one could not be saved on the device.") : problem.message)
    case .zap(let news): news.message
    }
  }

  private func notChanged(_ what: String, _ silent: [RelayURL]) -> String {
    Sentences.joined(
      what, Self.noAnswer(from: silent),
      settingsPage != nil
        ? String(
          localized: """
            Try again later. If your relays are gone, change them in Settings, under Your relays on the account's page.
            """)
        : String(localized: "Try again later."))
  }

  private static func notChanged(_ record: AccountRecord) -> String {
    switch record {
    case .profile:
      String(localized: "Your relays did not say what your newest profile is, so it was not changed.")
    case .follows:
      String(localized: "Your relays did not say what your newest follow list is, so it was not changed.")
    case .pins:
      String(localized: "Your relays did not say what your newest list of pinned posts is, so it was not changed.")
    case .bookmarks:
      String(localized: "Your relays did not say what your newest bookmarks are, so they were not changed.")
    case .emoji:
      String(localized: "Your relays did not say what your newest list of custom emoji is, so it was not changed.")
    case .relays:
      String(localized: "Your relays did not say what your newest relay list is, so it was not changed.")
    case .messageRelays:
      String(localized: "Your relays did not say what your newest list of message relays is, so it was not changed.")
    }
  }

  /// The first three, so that the user can see which relay is down.
  private static func noAnswer(from silent: [RelayURL]) -> String {
    guard !silent.isEmpty else { return "" }
    let named = silent.prefix(3).map(\.shownHost).formatted(.list(type: .and, width: .narrow))
    guard silent.count > 3 else { return String(localized: "No answer from \(named).") }
    return String(localized: "No answer from \(named) and \(silent.count - 3) more.")
  }

  /// What the author of somebody else's post said about it.
  private static func notPassedOn(_ refusal: ComposeRefusal) -> String {
    guard refusal == .ended else { return String(localized: "Its author does not allow this post to be reposted.") }
    return String(localized: "Its author gave this post a time limit, which has passed. Nothing was sent.")
  }

  private static func message(_ refusal: ComposeRefusal) -> String {
    switch refusal {
    case .empty: String(localized: "There is no text to post.")
    case .containsPrivateKey:
      String(
        localized: """
          The text, the reason for the warning or a description contains a private key. It was not posted.
          """)
    case .tooLong: String(localized: "The text is too long to post.")
    case .unsupportedKind: String(localized: "This kind of post cannot be answered yet.")
    case .protected, .ended: notPassedOn(refusal)
    case .notOwnEvent: String(localized: "Only your own posts can be deleted.")
    case .unreadableProfile:
      String(
        localized: """
          Your newest profile could not be read, so it was not changed: what other apps keep in it would be lost.
          """)
    case .noWriteRelay:
      String(localized: "At least one relay must be for writing, or you could not post. The relays were not saved.")
    case .noReadRelay:
      String(
        localized: "At least one relay must be for reading, or nobody could reach you. The relays were not saved.")
    case .noMessageRelay: String(localized: "At least one relay must take your messages. The relays were not saved.")
    }
  }
}

extension RelayURL {
  /// The relay's host, or its whole address when it has none to read.
  var shownHost: String { Self.displayForm(of: URL(string: string)?.host() ?? string) }
}
