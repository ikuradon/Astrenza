import CryptoKit
import Foundation
import NostrKit
import Pictures
import Store
import Testing
import TimelineSources

@testable import Astrenza

/// Pictures in the composer (docs/spec.md, "Pictures in a post"), with a server in memory that checks what the account
/// signed for each upload.
@MainActor @Suite(.hangCap)
struct ComposerPicturesTests {
  static let signer = AccountWriterTests.signer
  static let post = AccountWriterTests.post

  let backend = FakeBackend()
  let sync = FakeSync()
  var server: FixturePictureServer { backend.pictures.server }

  func writer(naming name: String? = "pictures.example.com") async throws -> AccountWriter {
    backend.timelineStore = FixtureEventStore([Self.post])
    try backend.keys.save(Self.signer.accountKey, for: Self.signer.publicKey)
    if let name { backend.pictures.savePictureServer(name, of: Self.signer.publicKey) }
    let writer = AccountWriter(
      account: Self.signer.publicKey, activity: OwnActivityModel(account: Self.signer.publicKey), backend: backend,
      now: { 1_700_000_100 })
    await writer.attach(sync)
    return writer
  }

  func open(_ writer: AccountWriter, _ place: DraftPlace = .newPost) -> ComposerModel {
    let model = ComposerModel(writer: writer, place: place)
    model.open()
    return model
  }

  static func picks(_ numbers: Int...) -> [ComposerPictures.Pick] {
    numbers.map { number in { FixturePictures.pick(number) } }
  }

  /// The address the server in memory gives a picture.
  static func address(_ picture: DraftPicture) -> String { "https://cdn.example.com/\(picture.sha256).jpg" }

  @Test func picturesAreUploadedOnlyWhenPostedAndNamedInThePost() async throws {
    let writer = try await writer()
    let model = open(writer, .reply(to: Self.post.id))
    await model.addPictures(Self.picks(1, 2))
    let pictures = model.pictures.items
    #expect(pictures.count == 2 && model.canPost, "pictures alone are a post")
    model.pictures.describe(pictures[0], "Hills")
    model.text = "look"
    #expect(server.asked == 0)

    await model.post()
    #expect(model.isPosted && model.problem == nil)
    #expect(server.uploads.map(\.account) == [Self.signer.publicKey, Self.signer.publicKey])
    #expect(server.uploads.map(\.host) == ["pictures.example.com", "pictures.example.com"])
    let sent = server.uploads.map { SHA256.hash(data: $0.file).map { String(format: "%02x", $0) }.joined() }
    #expect(sent == pictures.map(\.sha256))
    let post = try #require(await sync.published.first)
    #expect(await sync.published.count == 1)
    #expect(post.content == (["look"] + pictures.map(Self.address)).joined(separator: "\n"))
    #expect(post.mediaAttachments.map(\.sha256) == pictures.map(\.sha256))
    #expect(post.mediaAttachments.map(\.alt) == ["Hills", nil])
    #expect(post.mediaAttachments.first?.dimensions == .init(width: 1600, height: 1200))
    // Nothing of it is left for the next one.
    #expect(try writer.pictures().files.places().isEmpty)
    #expect(open(writer, .reply(to: Self.post.id)).pictures.items.isEmpty)
  }

  /// The draft survives the failure and the composer; what the server has is not sent again.
  @Test func postAgainUploadsOnlyWhatIsMissing() async throws {
    let writer = try await writer()
    let model = open(writer)
    model.text = "look"
    await model.addPictures(Self.picks(1, 2, 3))
    server.refuse(2, with: .status(413))
    await model.post()
    #expect(model.problem?.message.contains("too large for pictures.example.com") == true)
    #expect(!model.isPosted && model.canPost && model.text == "look" && model.pictures.items.count == 3)
    #expect(await sync.published.isEmpty)
    model.keepDraft()
    model.pictures.close()

    let again = open(writer)
    #expect(again.text == "look" && again.pictures.items == model.pictures.items)
    // The relays refuse the post itself: by then every picture is on the server.
    await sync.failPublishing(with: .noWriteRelays)
    await again.post()
    #expect(again.problem == .noWriteRelays && server.asked == 4 && server.uploads.count == 3)
    await sync.failPublishing(with: nil)
    await again.post()
    #expect(again.isPosted && server.asked == 4)
    #expect(await sync.published.first?.mediaAttachments.count == 3)
  }

  @Test func aSlowUploadCanBeStoppedAndPostsNothing() async throws {
    let model = open(try await writer())
    await model.addPictures(Self.picks(1))
    server.setSilent(true)
    let posting = Task { await model.post() }
    await eventually { server.asked == 1 }
    #expect(model.isPosting && model.pictures.uploading == 1)
    model.pictures.stopUpload()
    await posting.value
    #expect(!model.isPosted && !model.isPosting && model.problem == nil && model.pictures.items.count == 1)
    #expect(await sync.published.isEmpty)
    server.setSilent(false)
    await model.post()
    #expect(model.isPosted)
  }

  /// Neither on this device nor on the relays: the user is asked, and nothing is sent anywhere.
  @Test func withoutAServerTheUserIsAskedOnce() async throws {
    let writer = try await writer(naming: nil)
    let model = open(writer)
    await model.addPictures(Self.picks(1))
    await model.post()
    #expect(model.pictures.isAskingForServer && !model.isPosted && model.problem == nil && server.asked == 0)
    #expect(await sync.queries.map(\.spec.kinds) == [[PictureServer.listKind]])
    try writer.savePictureServer(try #require(PictureServer("mine.example.com")))
    await model.pictures.serverSaved()
    #expect(model.pictures.server?.server.name == "mine.example.com" && !model.pictures.isAskingForServer)
    await model.post()
    #expect(model.isPosted && server.uploads.map(\.host) == ["mine.example.com"])
    #expect(await writer.pictureServer()?.server.name == "mine.example.com")
  }

  @Test func theAccountsOwnListCountsBeforeTheServerNamedHere() async throws {
    let writer = try await writer()
    let list = Self.signer.sign(
      createdAt: 10, kind: PictureServer.listKind, tags: [["server", "https://listed.example.com"]], content: "")
    backend.timelineStore = FixtureEventStore([Self.post, list])
    let model = open(writer)
    await model.addPictures(Self.picks(1))
    await model.post()
    #expect(server.uploads.map(\.host) == ["listed.example.com"])
  }

  /// A key in a description neither leaves the device nor stays on it.
  @Test func aRefusedPostUploadsNothing() async throws {
    let writer = try await writer()
    let model = open(writer)
    await model.addPictures(Self.picks(1))
    let picture = try #require(model.pictures.items.first)
    model.pictures.describe(picture, "my key: \(FixtureData.writerNsec)")
    await model.post()
    #expect(model.problem == .refused(.containsPrivateKey))
    #expect(server.asked == 0 && !model.isPosted)
    #expect(open(writer).pictures.items.map(\.alt) == ["my key: "])
  }

  @Test func aPictureThatCannotBeReadLeavesTheOthersAlone() async throws {
    let writer = try await writer()
    let model = open(writer)
    let unreadable: ComposerPictures.Pick = { .failure(.tooLarge) }
    await model.addPictures(Self.picks(1) + [unreadable] + Self.picks(2, 1))
    #expect(model.problem == .picture(.tooLarge))
    #expect(model.pictures.items.count == 2, "the same picture twice is one")
    #expect(model.pictures.room == 2 && model.canPost)
    let first = try #require(model.pictures.items.first)
    model.pictures.remove(first)
    #expect(open(writer).pictures.items == model.pictures.items)
    #expect(throws: (any Error).self) { try writer.pictures().files.file(of: first, at: .newPost) }
  }

  /// One account's drafts and server never show in another's composer.
  @Test func anotherAccountSeesNoneOfIt() async throws {
    let model = open(try await writer())
    await model.addPictures(Self.picks(1))
    let other = AccountWriter(
      account: Self.post.pubkey, activity: OwnActivityModel(account: Self.post.pubkey), backend: backend)
    #expect(open(other).pictures.items.isEmpty)
    #expect(await other.pictureServer() == nil)
  }
}
