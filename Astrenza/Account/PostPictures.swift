import Foundation
import HTTPFetch
import NostrKit
import Pictures
import RelayCore
import RelayPool
import Store

/// What the pictures of one account's posts need: the files kept with its drafts, the server that was named on this
/// device, and the way there.
struct PostPictures {
  let files: DraftPictureFiles
  let setting: any PictureServerSetting
  let uploader: PictureUploader
  /// Keeps an uploaded file where the lists look for the picture at this address: nobody has to load, or in mobile data
  /// mode ask for, what they just posted.
  let keep: @Sendable (Data, String) async -> Void
}

/// Where the server named on this device stays, per account.
protocol PictureServerSetting: Sendable {
  func pictureServer(of account: PublicKey) throws -> String?
  func savePictureServer(_ name: String, of account: PublicKey) throws
}

extension GRDBStore: PictureServerSetting {
  private static let pictureServer = "picture-server"

  func pictureServer(of account: PublicKey) throws -> String? {
    try accountSettings(name: Self.pictureServer, account: account).flatMap { String(bytes: $0, encoding: .utf8) }
  }

  func savePictureServer(_ name: String, of account: PublicKey) throws {
    try saveAccountSettings(Data(name.utf8), name: Self.pictureServer, account: account)
  }
}

extension PictureUploader {
  /// The app's own, with time for a few megabytes on a slow connection.
  static let app = PictureUploader(
    loader: PublicHTTPSLoader(
      userAgent: RelayPoolConfiguration(seed: 0).userAgent, timeout: 120, meter: DataUseMeter.app.of(.pictures)))
}

/// Where an account's pictures go, and who said so.
enum PictureServerChoice: Hashable {
  /// The account's own list of servers, which other apps write (BUD-03).
  case list(PictureServer)
  /// Named on this device.
  case device(PictureServer)

  var server: PictureServer {
    switch self {
    case .list(let server), .device(let server): server
    }
  }
}

extension PictureProblem {
  var message: String {
    switch self {
    case .unreadable: String(localized: "A picture could not be read, so it was left out.")
    case .tooLarge: String(localized: "A picture is too large to read, so it was left out.")
    }
  }
}

extension PictureUploadProblem {
  /// In the app's own words: what a server says of its refusal is not shown.
  func message(_ server: String) -> String {
    switch self {
    case .load(.status(401)), .load(.status(403)):
      String(localized: "\(server) does not take pictures from this account.")
    case .load(.status(402)): String(localized: "\(server) wants to be paid for pictures.")
    case .load(.status(413)): String(localized: "The picture is too large for \(server).")
    case .load(.status(415)): String(localized: "\(server) does not take this kind of picture.")
    case .load(.status(429)): String(localized: "\(server) got too many pictures. Try again later.")
    case .load(.status(let status)): String(localized: "\(server) could not take the picture (error \(status)).")
    case .load(.timedOut): String(localized: "\(server) took too long.")
    case .load(.network): String(localized: "\(server) could not be reached.")
    case .load(.redirectRefused), .load(.notHTTPS), .load(.notAPublicHost):
      String(localized: "\(server) is not a server Astrenza can use.")
    case .load(.tooLarge), .badAnswer: String(localized: "\(server) did not say properly where the picture is now.")
    }
  }
}
