import Compose
import HTTPFetch
import NostrCrypto
import NostrKit
import Observation
import Pictures
import Store

/// The pictures in the composer (docs/spec.md, "Pictures in a post"), of every post of a thread: prepared and kept with
/// the draft as they are added, uploaded only for a post that is being sent.
@MainActor @Observable
final class ComposerPictures {
  /// What the picker, or a test, gives for one picture.
  typealias Pick = @Sendable () async -> Result<PreparedPicture, PictureProblem>

  nonisolated static let limit = 4
  static let altLimit = 1500
  /// The longer side of a thumbnail, in pixels: the sheet with the description shows it larger than the composer.
  private static let thumbnailSide = 720

  let place: DraftPlace
  /// Those of a post in its order.
  private(set) var items: [DraftPicture] = []
  /// By `DraftPicture.sha256`.
  private(set) var thumbnails: [String: DecodedImage] = [:]
  /// How many picked pictures are not ready yet.
  private(set) var adding = 0
  /// The post is being prepared, which can still be stopped: nothing was posted.
  private(set) var isUploading = false
  /// Which picture is on its way, counted from one, over all posts.
  private(set) var uploading: Int?
  /// How much of all their files went up, as a part of the whole.
  private(set) var sent: Double?
  /// Where they go; nil while nobody said.
  private(set) var server: PictureServerChoice?
  private(set) var isLookingForServer = false
  /// No relay said whether the account has a list of servers: the user is not asked for one, or the one they name could
  /// be another than their list says.
  private(set) var isServerUnknown = false
  /// The user has to name a server before anything can be uploaded.
  var isAskingForServer = false
  /// Whose draft they are of, and who posts them. Asked each time: a copy of the one who posts could be another account
  /// than the post's.
  @ObservationIgnored private let author: ComposerAuthor
  /// The files stay with this one's draft.
  var home: AccountWriter { author.home }
  /// Says where they go and signs each upload.
  private var writer: AccountWriter { author.writer }
  @ObservationIgnored private var additions: Task<WriteProblem?, Never>?
  @ObservationIgnored private var uploads: Task<Result<[String: [UploadedPicture]]?, WriteProblem>, Never>?

  init(author: ComposerAuthor, place: DraftPlace) {
    (self.author, self.place) = (author, place)
  }

  /// Another account posts them from now on. What the one before has on a server is that one's: each file goes up again,
  /// to the new one's server and in its name.
  func authorChanged() {
    (server, isServerUnknown, isLookingForServer) = (nil, false, false)
    guard items.contains(where: { $0.upload != nil }) else { return }
    for index in items.indices { items[index].forgetUpload() }
    save()
  }

  /// `post`: which one of the thread (`PostDraft.id`).
  func items(of post: String) -> [DraftPicture] { items.filter { $0.post == post } }
  func has(_ post: String) -> Bool { items.contains { $0.post == post } }
  func room(in post: String) -> Int { max(0, Self.limit - items(of: post).count - adding) }

  // MARK: - The draft

  /// Brings back the draft's pictures. Those of a post it does not have any more are gone with it.
  func open(posts: [String]) {
    guard let files = try? home.pictures().files else { return }
    let kept = files.pictures(at: place)
    items = kept.filter { posts.contains($0.post) }
    if items != kept { save() }
    files.removeStrays(at: place)
  }

  /// The composer closed: a picture that is not in the draft by now does not come into it.
  func close() { additions?.cancel() }

  /// Adds what was picked, one after the other, since a full picture takes much memory while it is drawn. One that cannot
  /// be added leaves the others alone; returns why.
  func add(_ picks: [Pick], to post: String) async -> WriteProblem? {
    guard additions == nil else { return .notReady }
    let picks = picks.prefix(room(in: post))
    guard !picks.isEmpty else { return nil }
    adding = picks.count
    let task = Task {
      var problem: WriteProblem?
      for pick in picks {
        let picked = await pick()
        guard !Task.isCancelled else { break }
        do throws(WriteProblem) { try await keep(picked, in: post) } catch { problem = problem ?? error }
        adding -= 1
      }
      return problem
    }
    additions = task
    let problem = await task.value
    (additions, adding) = (nil, 0)
    return problem
  }

  private func keep(
    _ picked: Result<PreparedPicture, PictureProblem>, in post: String
  ) async throws(WriteProblem) {
    let prepared: PreparedPicture
    do { prepared = try picked.get() } catch { throw .picture(error) }
    // Picked twice.
    let picture = DraftPicture(prepared, post: post)
    guard !items.contains(where: { $0.id == picture.id }) else { return }
    guard let files = try? home.pictures().files else { throw .notReady }
    let place = place
    let isWritten = await Task.detached { (try? files.write(prepared, at: place)) != nil }.value
    items.append(picture)
    guard isWritten, !Task.isCancelled, save() else {
      remove([picture])
      if Task.isCancelled { return }
      throw .pictureNotKept
    }
  }

  func remove(_ picture: DraftPicture) { remove([picture]) }

  /// The post was taken out of the thread.
  func removeAll(of post: String) { remove(items(of: post)) }

  /// A file goes with the last post that has it.
  private func remove(_ pictures: [DraftPicture]) {
    guard !pictures.isEmpty else { return }
    items.removeAll { pictures.contains($0) }
    save()
    for sha256 in Set(pictures.map(\.sha256)).subtracting(items.map(\.sha256)) {
      thumbnails[sha256] = nil
      try? home.pictures().files.remove(sha256, at: place)
    }
  }

  /// Puts the picture before another one of its post; nil: at the end.
  func move(_ id: DraftPicture.ID, before next: DraftPicture.ID?) {
    guard id != next, let index = items.firstIndex(where: { $0.id == id }) else { return }
    let picture = items.remove(at: index)
    items.insert(picture, at: next.flatMap { next in items.firstIndex { $0.id == next } } ?? items.endIndex)
    save()
  }

  /// What the picture shows, for people who cannot see it.
  func describe(_ picture: DraftPicture, _ alt: String) {
    guard let index = items.firstIndex(where: { $0.id == picture.id }), items[index].alt != alt else { return }
    items[index].alt = String(alt.prefix(Self.altLimit))
    save()
  }

  /// A post is out: nothing of it stays as a draft, and those of the last one are shown until the composer has closed. Its
  /// files go where the lists look for the pictures, but only under an address that names the file. Under any other the
  /// server could put them in place of somebody else's picture.
  func posted(_ post: String, isLast: Bool = false) async {
    let posted = items(of: post)
    guard !posted.isEmpty, let kept = try? home.pictures() else { return }
    let place = place
    let shown = await Task.detached {
      posted.compactMap { picture in
        picture.namedAddress.flatMap { address in
          (try? kept.files.file(of: picture, at: place)).map { (file: $0, address: address) }
        }
      }
    }.value
    if isLast { kept.files.removeAll(at: place) } else { remove(posted) }
    for picture in shown { await kept.keep(picture.file, picture.address) }
  }

  @discardableResult private func save() -> Bool {
    (try? home.savePictures(items, at: place)) != nil
  }

  func loadThumbnails() async {
    guard let files = try? home.pictures().files else { return }
    for picture in items where thumbnails[picture.sha256] == nil {
      let (place, side) = (place, Self.thumbnailSide)
      thumbnails[picture.sha256] = await Task.detached {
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
  func readServer() async {
    let asked = writer
    let known = await asked.pictureServer()
    // Another account posts them by now.
    if asked === writer { server = known }
  }

  private func askForServer() async throws(WriteProblem) {
    let asked = writer
    (isLookingForServer, isServerUnknown) = (true, false)
    defer { if asked === writer { isLookingForServer = false } }
    do {
      let found = try await asked.findPictureServer()
      if asked === writer { server = found }
    } catch {
      if asked === writer { isServerUnknown = !Task.isCancelled }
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

  /// How many files are not on the server, as far as is known.
  var toUpload: Int {
    let missing = items.filter { picture in
      server.map { picture.address(on: $0.server) == nil } ?? (picture.upload == nil)
    }
    return Set(missing.map(\.sha256)).count
  }

  /// Nobody said what they show.
  var undescribed: [DraftPicture] { items.filter { $0.alt.allSatisfy(\.isWhitespace) } }

  /// The post's pictures as they will be, to see before anything is on a server whether it would be refused. Those
  /// addresses that are not known yet are as long as usual.
  func expected(of post: String) -> [UploadedPicture] {
    items(of: post).map {
      $0.uploaded(at: $0.upload?.url ?? "https://pictures.example.com/\($0.sha256)/\($0.sha256).jpeg")
    }
  }

  /// The pictures of every post, uploaded where they were not yet. Nil: the user stopped it, or has to name a server
  /// first.
  func upload() async throws(WriteProblem) -> [String: [UploadedPicture]]? {
    guard !items.isEmpty else { return [:] }
    let task = Task { () -> Result<[String: [UploadedPicture]]?, WriteProblem> in
      do throws(WriteProblem) { return .success(try await uploadAll()) } catch { return .failure(error) }
    }
    (uploads, isUploading) = (task, true)
    let result = await task.value
    (uploads, isUploading, uploading, sent) = (nil, false, nil, nil)
    guard !task.isCancelled else { return nil }
    return try result.get()
  }

  func stopUpload() { uploads?.cancel() }

  private func uploadAll() async throws(WriteProblem) -> [String: [UploadedPicture]]? {
    guard let server = try await serverForPost() else { return nil }
    var uploaded: [String: [UploadedPicture]] = [:]
    let sizes = sizes(notOn: server)
    let whole = sizes.values.reduce(0, +)
    var done = 0.0
    for (index, picture) in items.enumerated() {
      guard !Task.isCancelled else { return nil }
      // Another post of the thread may have the same file.
      let known = items.lazy.filter { $0.sha256 == picture.sha256 }.compactMap { $0.address(on: server) }.first
      if known == nil { uploading = index + 1 }
      let size = known == nil ? sizes[picture.sha256] ?? 0 : 0
      let address =
        if let known { known } else {
          try await writer.upload(picture, at: place, of: home, to: server) { [weak self, done] part in
            Task { @MainActor in self?.wentUp((done + size * part) / whole) }
          }
        }
      done += size
      if picture.address(on: server) == nil {
        items[index].setUploaded(at: address, on: server)
        save()
      }
      uploaded[picture.post, default: []].append(picture.uploaded(at: address))
    }
    return uploaded
  }

  /// How many bytes each file has that is not on `server`, by `DraftPicture.sha256`.
  private func sizes(notOn server: PictureServer) -> [String: Double] {
    guard let files = try? home.pictures().files else { return [:] }
    let missing = items.filter { $0.address(on: server) == nil }
    return Dictionary(missing.map { ($0.sha256, Double(files.size(of: $0, at: place) ?? 0)) }) { size, _ in size }
  }

  private func wentUp(_ part: Double) {
    if uploading != nil, part.isFinite { sent = max(sent ?? 0, part) }
  }
}
