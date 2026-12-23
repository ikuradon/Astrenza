import Compose
import ContentParser
import Foundation
import NostrCrypto
import NostrKit
import Pictures
import RelayCore
import Store
import StoreCore
import Sync
import SyncCore

/// The pictures of the account's posts (docs/spec.md, "Pictures in a post"): where they go, and the upload, which the
/// account's key allows for one file at a time.
extension AccountWriter {
  /// The account's own list counts before the server named on this device. `asking`: when neither is known, its relays
  /// are asked for the list, which takes a moment.
  func pictureServer(asking: Bool = false) async -> PictureServerChoice? {
    if let known = await knownPictureServer() { return known }
    guard asking, let sync else { return nil }
    let spec = QuerySpec(authors: [account], kinds: [PictureServer.listKind], pages: 1, recordsCoverage: false)
    for await case .ended in await sync.query(spec, readsLocal: false) { break }
    return await knownPictureServer()
  }

  private func knownPictureServer() async -> PictureServerChoice? {
    let filter = Filter(authors: [account], kinds: [PictureServer.listKind], limit: 1)
    let list = await read { try $0.events(matching: filter).first }
    if let server = list.flatMap(PictureServer.init(list:)) { return .list(server) }
    let named = try? pictures().setting.pictureServer(of: account)
    return named.flatMap(PictureServer.init).map(PictureServerChoice.device)
  }

  func savePictureServer(_ server: PictureServer) throws {
    try pictures().setting.savePictureServer(server.name, of: account)
  }

  func pictures() throws -> PostPictures { try backend.pictures(for: account) }

  /// The list of a draft's pictures. As with the text, private keys never go to the disk.
  func savePictures(_ pictures: [DraftPicture], at place: DraftPlace) throws {
    let kept = pictures.map { picture in
      var picture = picture
      picture.alt = DraftTags.withoutPrivateKeys(picture.alt)
      return picture
    }
    try self.pictures().files.save(kept, at: place)
  }

  /// Uploads one picture of a draft and returns its address.
  func upload(
    _ picture: DraftPicture, at place: DraftPlace, to server: PictureServer
  ) async throws(WriteProblem) -> String {
    guard let pictures = try? pictures() else { throw .notReady }
    let files = pictures.files
    guard let file = await Task.detached(operation: { try? files.file(of: picture, at: place) }).value else {
      throw .pictureGone
    }
    let now = Int64(Date.now.timeIntervalSince1970)
    let word = try await signed(.uploadAuthorization(sha256: picture.sha256, host: server.host, now: now))
    let address: String
    do throws(PictureUploadProblem) {
      address = try await pictures.uploader.upload(file, of: picture, to: server, authorization: word)
    } catch {
      throw .notUploaded(error, server: server.name)
    }
    await pictures.keep(file, address)
    return address
  }
}
