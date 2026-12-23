import Foundation
import NostrCrypto
import NostrKit
import SignerCore
import Testing
import TimelineSources

@testable import Astrenza

/// What waits for a signer that takes its time, and what ends the wait.
extension RemoteSignerAccountTests {
  /// Each upload is allowed by the signer, and Cancel ends the wait for that too. A permission that waited too long for
  /// its user would end during the upload, so another one is asked for.
  @Test func anUploadTheSignerHasToAllowCanBeStoppedAndNeverGetsAnOldPermission() async throws {
    let writer = try await writer()
    let server = backend.pictures.server
    backend.pictures.savePictureServer("pictures.example.com", of: Self.account)
    let model = ComposerModel(writer: writer, place: .newPost)
    model.open()
    await model.addPictures(ComposerPicturesTests.picks(1))
    signer.answers { _ in .nothing }
    let posting = Task { await model.post() }
    await eventually { signer.asked.contains("sign_event") }
    #expect(model.pictures.isUploading)
    model.pictures.stopUpload()
    await posting.value
    #expect(!model.isPosted && !model.isPosting && model.problem == nil && model.pictures.items.count == 1)
    #expect(await sync.published.isEmpty)
    #expect(server.asked == 0)

    signer.answers { _ in .signs(after: .zero) }
    let now = Int64(Date.now.timeIntervalSince1970)
    var times = [now - 200, now]
    writer.clock = { times.isEmpty ? now : times.removeFirst() }
    await model.post()
    #expect(model.isPosted && server.uploads.count == 1)
    // The one that was stopped, two for the picture, and the post.
    #expect(signer.asked.filter { $0 == "sign_event" }.count == 4)
  }
}
