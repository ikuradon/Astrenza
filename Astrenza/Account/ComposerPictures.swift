import Compose
import HTTPFetch
import NostrCrypto
import NostrKit
import Observation
import Pictures
import Store

/// The pictures in the composer (docs/spec.md, "Pictures in a post"): prepared and kept with the draft as they are added,
/// uploaded only for a post that is being sent.
@MainActor @Observable
final class ComposerPictures {
  /// What the picker, or a test, gives for one picture.
  typealias Pick = @Sendable () async -> Result<PreparedPicture, PictureProblem>

  static let limit = 4
  static let altLimit = 1500
  /// The longer side of a thumbnail, in pixels: the sheet with the description shows it larger than the composer.
  private static let thumbnailSide = 720

  let place: DraftPlace
  private(set) var items: [DraftPicture] = []
  private(set) var thumbnails: [String: DecodedImage] = [:]
  /// How many picked pictures are not ready yet.
  private(set) var adding = 0
  /// The post is being prepared, which can still be stopped: nothing was posted.
  private(set) var isUploading = false
  /// Which picture is on its way, counted from one.
  private(set) var uploading: Int?
  /// Where they go; nil while nobody said.
  private(set) var server: PictureServerChoice?
  private(set) var isLookingForServer = false
  /// No relay said whether the account has a list of servers: the user is not asked for one, or the one they name could
  /// be another than their list says.
  private(set) var isServerUnknown = false
  /// The user has to name a server before anything can be uploaded.
  var isAskingForServer = false
  @ObservationIgnored private let writer: AccountWriter
  @ObservationIgnored private var additions: Task<WriteProblem?, Never>?
  @ObservationIgnored private var uploads: Task<Result<[UploadedPicture]?, WriteProblem>, Never>?

  init(writer: AccountWriter, place: DraftPlace) {
    self.writer = writer
    self.place = place
  }

  var room: Int { max(0, Self.limit - items.count - adding) }

  // MARK: - The draft

  /// Brings back the draft's pictures.
  func open() {
    guard let files = try? writer.pictures().files else { return }
    files.removeStrays(at: place)
    items = files.pictures(at: place)
  }

  /// The composer closed: a picture that is not in the draft by now does not come into it.
  func close() { additions?.cancel() }

  /// Adds what was picked, one after the other, since a full picture takes much memory while it is drawn. One that cannot
  /// be added leaves the others alone; returns why.
  func add(_ picks: [Pick]) async -> WriteProblem? {
    let picks = picks.prefix(room)
    guard additions == nil, !picks.isEmpty else { return nil }
    adding = picks.count
    let task = Task {
      var problem: WriteProblem?
      for pick in picks {
        let picked = await pick()
        guard !Task.isCancelled else { break }
        do throws(WriteProblem) { try await keep(picked) } catch { problem = problem ?? error }
        adding -= 1
      }
      return problem
    }
    additions = task
    let problem = await task.value
    (additions, adding) = (nil, 0)
    return problem
  }

  private func keep(_ picked: Result<PreparedPicture, PictureProblem>) async throws(WriteProblem) {
    let prepared: PreparedPicture
    do { prepared = try picked.get() } catch { throw .picture(error) }
    // Picked twice.
    guard !items.contains(where: { $0.sha256 == prepared.sha256 }) else { return }
    guard let files = try? writer.pictures().files else { throw .notReady }
    let place = place
    let isWritten = await Task.detached { (try? files.write(prepared, at: place)) != nil }.value
    items.append(DraftPicture(prepared))
    guard isWritten, !Task.isCancelled, save() else {
      items.removeLast()
      files.remove(prepared.sha256, at: place)
      if Task.isCancelled { return }
      throw .pictureNotKept
    }
  }

  func remove(_ picture: DraftPicture) {
    items.removeAll { $0.id == picture.id }
    thumbnails[picture.id] = nil
    save()
    try? writer.pictures().files.remove(picture.sha256, at: place)
  }

  /// What the picture shows, for people who cannot see it.
  func describe(_ picture: DraftPicture, _ alt: String) {
    guard let index = items.firstIndex(where: { $0.id == picture.id }), items[index].alt != alt else { return }
    items[index].alt = String(alt.prefix(Self.altLimit))
    save()
  }

  /// The post is out: nothing of it stays as a draft. Its files go where the lists look for the pictures, but only under
  /// an address that names the file. Under any other the server could put them in place of somebody else's picture.
  func posted() async {
    guard let kept = try? writer.pictures() else { return }
    let (items, place) = (items, place)
    let shown = await Task.detached {
      let shown = items.compactMap { picture in
        picture.namedAddress.flatMap { address in
          (try? kept.files.file(of: picture, at: place)).map { (file: $0, address: address) }
        }
      }
      kept.files.removeAll(at: place)
      return shown
    }.value
    for picture in shown { await kept.keep(picture.file, picture.address) }
  }

  @discardableResult private func save() -> Bool {
    (try? writer.savePictures(items, at: place)) != nil
  }

  func loadThumbnails() async {
    guard let files = try? writer.pictures().files else { return }
    for picture in items where thumbnails[picture.id] == nil {
      let (place, side) = (place, Self.thumbnailSide)
      thumbnails[picture.id] = await Task.detached {
        (try? files.file(of: picture, at: place)).flatMap { ImageThumbnail.decode($0, maximumPixelSize: side) }
      }.value
    }
  }

  // MARK: - The server

  /// Finds out where the pictures would go, so that the composer says it before anything is sent. The relays are asked
  /// for the account's own list also when a server was named here: the list counts as soon as it is known.
  func findServer() async {
    guard !items.isEmpty, !isLookingForServer else { return }
    isLookingForServer = true
    await readServer()
    try? await askForServer()
  }

  /// What the device knows by now, such as after the question was closed.
  func readServer() async { server = await writer.pictureServer() }

  private func askForServer() async throws(WriteProblem) {
    (isLookingForServer, isServerUnknown) = (true, false)
    defer { isLookingForServer = false }
    do {
      server = try await writer.findPictureServer()
    } catch {
      isServerUnknown = !Task.isCancelled
      throw error
    }
  }

  /// The server this post's pictures go to: the one the composer named, if it named one. Nil: the user has to name one
  /// first, or stopped the post.
  private func serverForPost() async throws(WriteProblem) -> PictureServer? {
    let shown = server?.server
    await readServer()
    if server == nil { try await askForServer() }
    guard !Task.isCancelled else { return nil }
    guard let found = server?.server else {
      isAskingForServer = true
      return nil
    }
    guard shown == nil || shown == found else { throw .pictureServerChanged(to: found.name) }
    return found
  }

  // MARK: - The upload

  /// The pictures of the post with `text` and `warning`, uploaded where they were not yet. Nil: the user stopped it, or
  /// has to name a server first.
  func upload(for text: String, warning: String?) async throws(WriteProblem) -> [UploadedPicture]? {
    guard !items.isEmpty else { return [] }
    let task = Task { () -> Result<[UploadedPicture]?, WriteProblem> in
      do throws(WriteProblem) {
        return .success(try await uploadAll(for: text, warning: warning))
      } catch {
        return .failure(error)
      }
    }
    (uploads, isUploading) = (task, true)
    let result = await task.value
    (uploads, isUploading, uploading) = (nil, false, nil)
    guard !task.isCancelled else { return nil }
    return try result.get()
  }

  func stopUpload() { uploads?.cancel() }

  private func uploadAll(for text: String, warning: String?) async throws(WriteProblem) -> [UploadedPicture]? {
    // Refused before anything of it is on a server. The addresses are not known yet: these are as long as usual.
    let expected = items.map {
      $0.uploaded(at: $0.upload?.url ?? "https://pictures.example.com/\($0.sha256)/\($0.sha256).jpeg")
    }
    try await writer.check(text, pictures: expected, warning: warning, at: place)
    guard let server = try await serverForPost() else { return nil }
    var uploaded: [UploadedPicture] = []
    for (index, picture) in items.enumerated() {
      guard !Task.isCancelled else { return nil }
      if let address = picture.address(on: server) {
        uploaded.append(picture.uploaded(at: address))
        continue
      }
      uploading = index + 1
      let address = try await writer.upload(picture, at: place, to: server)
      items[index].setUploaded(at: address, on: server)
      save()
      uploaded.append(picture.uploaded(at: address))
    }
    return uploaded
  }
}
