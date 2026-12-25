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
  /// How many of the account's write relays, where other apps leave the list, are asked for it.
  private static let listRelays = 5
  /// How old the permission for an upload may be when the upload begins, in seconds.
  private static let permissionAge: Int64 = 150

  /// What this device knows: the account's own list counts before the server named here.
  func pictureServer() async -> PictureServerChoice? {
    let filter = Filter(authors: [account], kinds: [PictureServer.listKind], limit: 1)
    let list = await read { try $0.events(matching: filter).first }
    if let server = list.flatMap(PictureServer.init(list:)) { return .list(server) }
    let named = try? pictures().setting.pictureServer(of: account)
    return named.flatMap(PictureServer.init).map(PictureServerChoice.device)
  }

  /// Asks the account's relays for the list, unless it is here. Nil: at least one of them answered, and there is none.
  /// When none answered, a server named on this device still counts; without one nobody knows, and the user must not be
  /// asked for what the list may say.
  func findPictureServer() async throws(WriteProblem) -> PictureServerChoice? {
    if case .list(let server) = await pictureServer() { return .list(server) }
    let isAnswered = await askForPictureServers()
    let found = await pictureServer()
    guard found != nil || isAnswered else { throw .pictureServerUnknown }
    return found
  }

  /// Whether a relay answered; what it has is in the store by then. These relays and no others: the empty answer of one
  /// the account does not write to would say nothing.
  private func askForPictureServers() async -> Bool {
    guard let sync else { return false }
    let relays = Array(await sync.writeRelays().prefix(Self.listRelays))
    guard !relays.isEmpty else { return false }
    var spec = QuerySpec(authors: [account], kinds: [PictureServer.listKind], pages: 1, recordsCoverage: false)
    spec.relays = relays
    for await case .ended(let end) in await sync.query(spec, readsLocal: false) {
      guard case .partial(let reasons) = end else { return true }
      var silent: Set<RelayURL> = []
      for reason in reasons {
        switch reason {
        // Cut by its one page, after it sent a list. One that names no server the app can use is an answer too.
        case .cut, .stopped(_, .stalled(.pageBudget)), .mobileData: continue
        case .stopped(let relay, _), .unstored(let relay): silent.insert(relay)
        case .noRelay, .paused: return false
        }
      }
      return !silent.isSuperset(of: relays)
    }
    return false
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

  /// Refuses what `post`, `reply` or `quote` would refuse, while nothing of it is on a server.
  func check(
    _ text: String, pictures: [UploadedPicture], warning: String?, at place: DraftPlace
  ) async throws(WriteProblem) {
    guard canWrite else { throw .readOnly }
    guard let sync else { throw .notReady }
    guard await !sync.writeRelays().isEmpty else { throw .noWriteRelays }
    var subject: Event?
    var hint: RelayURL?
    if case .reply(let post) = place { subject = try await stored(post) }
    if case .quote(let post) = place { subject = try await stored(post) }
    if let subject { hint = await sync.relayHint(for: subject.pubkey) }
    do throws(ComposeRefusal) {
      switch (place, subject) {
      case (.reply, let subject?):
        _ = try EventDraft.reply(
          text, pictures: pictures, warning: warning, to: subject, seenOn: hint, by: account, createdAt: 0)
      case (.quote, let subject?):
        _ = try EventDraft.quote(
          text, pictures: pictures, warning: warning, of: subject, seenOn: hint, by: account, createdAt: 0)
      default: _ = try EventDraft.note(text, pictures: pictures, warning: warning, createdAt: 0)
      }
    } catch {
      throw .refused(error)
    }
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
    let word = try await permission(for: picture, on: server)
    do throws(PictureUploadProblem) {
      return try await pictures.uploader.upload(file, of: picture, to: server, authorization: word)
    } catch {
      throw .notUploaded(error, server: server.name)
    }
  }

  /// The account's word that `server` may store the picture. It ends five minutes after it was asked for, and a remote
  /// signer may take most of them. One of which more than half is gone is not used, since the upload has two minutes and
  /// the server's clock may be ahead: the signer, whose user is there by then, is asked once more.
  private func permission(for picture: DraftPicture, on server: PictureServer) async throws(WriteProblem) -> Event {
    for _ in 1...2 {
      let asked = clock()
      let word = try await signed(.uploadAuthorization(sha256: picture.sha256, host: server.host, now: asked))
      if clock() - asked <= Self.permissionAge { return word }
    }
    throw .permissionLate
  }
}
