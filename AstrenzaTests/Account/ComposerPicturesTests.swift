import CryptoKit
import Foundation
import NostrKit
import Pictures
import RelayCore
import Store
import SyncCore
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

  func open(_ writer: AccountWriter, _ place: DraftPlace = .newPost) async -> ComposerModel {
    let model = ComposerModel(writer: writer, place: place)
    await model.open()
    return model
  }

  static func picks(_ numbers: Int...) -> [ComposerPictures.Pick] {
    numbers.map { number in { FixturePictures.pick(number) } }
  }

  /// The address the server in memory gives a picture.
  static func address(_ picture: DraftPicture) -> String { "https://cdn.example.com/\(picture.sha256).jpg" }

  @Test func picturesAreUploadedOnlyWhenPostedAndNamedInThePost() async throws {
    let writer = try await writer()
    let model = await open(writer, .reply(to: Self.post.id))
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
    #expect(await open(writer, .reply(to: Self.post.id)).pictures.items.isEmpty)
  }

  /// The draft survives the failure and the composer; what the server has is not sent again.
  @Test func postAgainUploadsOnlyWhatIsMissing() async throws {
    let writer = try await writer()
    let model = await open(writer)
    model.text = "look"
    await model.addPictures(Self.picks(1, 2, 3))
    server.refuse(2, with: .status(413))
    await model.post()
    #expect(model.problem?.message.contains("too large for pictures.example.com") == true)
    #expect(!model.isPosted && model.canPost && model.text == "look" && model.pictures.items.count == 3)
    #expect(await sync.published.isEmpty)
    model.keepDraft()
    model.pictures.close()

    let again = await open(writer)
    #expect(again.text == "look" && again.pictures.items == model.pictures.items)
    // The post itself fails, which nobody could know before: by then every picture is on the server.
    await sync.failPublishing(with: .storeFailed("full"))
    await again.post()
    #expect(again.problem == .notStored && server.asked == 4 && server.uploads.count == 3)
    #expect(backend.pictures.kept.withLock { $0 }.isEmpty)
    await sync.failPublishing(with: nil)
    await again.post()
    #expect(again.isPosted && server.asked == 4)
    #expect(await sync.published.first?.mediaAttachments.count == 3)
    #expect(backend.pictures.kept.withLock { $0 } == again.pictures.items.map(Self.address))
  }

  /// Without a relay to post to no picture goes to a server.
  @Test func anAccountWithoutRelaysUploadsNothing() async throws {
    let model = await open(try await writer())
    await model.addPictures(Self.picks(1))
    await sync.setWriteRelays([])
    await model.post()
    #expect(model.problem == .noWriteRelays && server.asked == 0 && model.pictures.items.count == 1)
  }

  /// A server could say a picture is at the address of somebody's avatar, which every list would then draw as this one.
  @Test func aFileIsNotKeptUnderAnAddressThatDoesNotNameIt() async throws {
    let model = await open(try await writer())
    await model.addPictures(Self.picks(1))
    server.setAddress("https://avatars.example.com/somebody.jpg")
    await model.post()
    #expect(model.isPosted && backend.pictures.kept.withLock { $0 }.isEmpty)
  }

  @Test func aSlowUploadCanBeStoppedAndPostsNothing() async throws {
    let model = await open(try await writer())
    await model.addPictures(Self.picks(1))
    server.setSilent(true)
    let posting = Task { await model.post() }
    await eventually { server.asked == 1 }
    #expect(model.isPosting && model.pictures.uploading == 1)
    // The server took half of it, and says nothing.
    await eventually { model.pictures.sent == 0.5 }
    model.pictures.stopUpload()
    await posting.value
    #expect(!model.isPosted && !model.isPosting && model.problem == nil && model.pictures.items.count == 1)
    #expect(model.pictures.sent == nil)
    #expect(await sync.published.isEmpty)
    server.setSilent(false)
    await model.post()
    #expect(model.isPosted)
  }

  /// The share that went up is of all the pictures of the post, by their sizes: half of the first of two.
  @Test func anUploadSaysHowMuchOfAllItsPicturesWentUp() async throws {
    let writer = try await writer()
    let model = await open(writer)
    await model.addPictures(Self.picks(1, 2))
    let files = try writer.pictures().files
    let sizes = model.pictures.items.compactMap { files.size(of: $0, at: .newPost).map(Double.init) }
    try #require(sizes.count == 2)
    server.setSilent(true)
    let posting = Task { await model.post() }
    await eventually { model.pictures.sent != nil }
    #expect(model.pictures.uploading == 1)
    let sent = try #require(model.pictures.sent)
    #expect(abs(sent - sizes[0] / 2 / (sizes[0] + sizes[1])) < 0.001)
    model.pictures.stopUpload()
    await posting.value
  }

  /// Neither on this device nor on the relays: the user is asked, and nothing is sent anywhere.
  @Test func withoutAServerTheUserIsAskedOnce() async throws {
    let writer = try await writer(naming: nil)
    let model = await open(writer)
    await model.addPictures(Self.picks(1))
    await model.post()
    #expect(model.pictures.isAskingForServer && !model.isPosted && model.problem == nil && server.asked == 0)
    #expect(await sync.queries.map(\.spec.kinds) == [[PictureServer.listKind]])
    try writer.savePictureServer(try #require(PictureServer("mine.example.com")))
    await model.pictures.readServer()
    #expect(model.pictures.server?.server.name == "mine.example.com")
    await model.post()
    #expect(model.isPosted && server.uploads.map(\.host) == ["mine.example.com"])
    #expect(await writer.pictureServer()?.server.name == "mine.example.com")
  }

  /// Somebody whose relays do not answer may have a list: a server they named now could be another than it says.
  @Test func silentRelaysAreNoWordThatThereIsNoList() async throws {
    let (one, two) = (RelayURL("wss://one.example.com"), RelayURL("wss://two.example.com"))
    await sync.setWriteRelays([one, two])
    let dead = [one, two].map { QueryPartialReason.stopped($0, .stalled(.unreachable)) }
    // The other one sent a list that names no server the app can use.
    let cut = QueryPartialReason.stopped(two, .stalled(.pageBudget))
    await sync.setOtherAnswers([.init(end: .partial(dead)), .init(end: .partial([dead[0], cut]))])
    let model = await open(try await writer(naming: nil))
    await model.addPictures(Self.picks(1))
    await model.post()
    #expect(
      model.problem == .pictureServerUnknown && !model.pictures.isAskingForServer && model.pictures.isServerUnknown)
    #expect(model.canPost && server.asked == 0)
    // One dead relay is not in the way.
    await model.post()
    #expect(model.problem == nil && model.pictures.isAskingForServer && server.asked == 0)
    #expect(await sync.queries.map(\.spec.relays) == [[one, two], [one, two]])
  }

  /// The list is found although a server was named here, and counts from then on. The composer said another one by then:
  /// it says the new one first, and that one gets every picture.
  @Test func theAccountsOwnListCountsAsSoonAsItIsKnown() async throws {
    let list = Self.signer.sign(
      createdAt: 10, kind: PictureServer.listKind, tags: [["server", "https://listed.example.com"]], content: "")
    let writer = try await writer()
    let model = await open(writer)
    let store = RecordingStore([])
    backend.timelineStore = store
    await sync.setAnswerStore(store)
    await model.addPictures(Self.picks(1))
    await model.pictures.findServer()
    #expect(model.pictures.server?.server.name == "pictures.example.com")
    await sync.failPublishing(with: .storeFailed("full"))
    await model.post()
    #expect(model.problem == .notStored && server.uploads.map(\.host) == ["pictures.example.com"])

    await sync.failPublishing(with: nil)
    await sync.setOtherAnswers([.init(events: [list])])
    // Another screen, or the next launch, asked.
    _ = try await writer.findPictureServer()
    await model.post()
    #expect(model.problem == .pictureServerChanged(to: "listed.example.com") && server.asked == 1)
    #expect(model.pictures.server?.server.name == "listed.example.com")
    await model.post()
    #expect(model.isPosted && server.uploads.map(\.host) == ["pictures.example.com", "listed.example.com"])
  }

  /// A key in a description neither leaves the device nor stays on it.
  @Test func aRefusedPostUploadsNothing() async throws {
    let writer = try await writer()
    let model = await open(writer)
    await model.addPictures(Self.picks(1))
    let picture = try #require(model.pictures.items.first)
    model.pictures.describe(picture, "my key: \(FixtureData.writerNsec)")
    await model.post()
    #expect(model.problem == .refused(.containsPrivateKey))
    #expect(server.asked == 0 && !model.isPosted)
    #expect(await open(writer).pictures.items.map(\.alt) == ["my key: "])
  }

  @Test func aPictureThatCannotBeReadLeavesTheOthersAlone() async throws {
    let writer = try await writer()
    let model = await open(writer)
    let unreadable: ComposerPictures.Pick = { .failure(.tooLarge) }
    await model.addPictures(Self.picks(1) + [unreadable] + Self.picks(2, 1))
    #expect(model.problem == .picture(.tooLarge))
    #expect(model.pictures.items.count == 2, "the same picture twice is one")
    #expect(model.pictures.room(in: "") == 2 && model.canPost)
    let first = try #require(model.pictures.items.first)
    model.pictures.remove(first)
    #expect(await open(writer).pictures.items == model.pictures.items)
    #expect(throws: (any Error).self) { try writer.pictures().files.file(of: first, at: .newPost) }
  }

  /// A fifth one is refused and the four stay; those left when the composer closes are there when it opens again.
  @Test func aPostTakesFourPicturesAndItsDraftKeepsThem() async throws {
    let writer = try await writer()
    let model = await open(writer)
    await model.addPictures(Self.picks(1, 2, 3, 4, 5))
    let four = model.pictures.items
    #expect(model.problem == .tooManyPictures && four.count == 4)
    #expect(model.pictures.room(in: model.draft.id) == 0)
    await model.addPictures(Self.picks(5))
    #expect(model.problem == .tooManyPictures && model.pictures.items == four)
    model.pictures.remove(try #require(four.first))
    model.close()
    #expect(await open(writer).pictures.items == Array(four.dropFirst()))
  }

  /// One account's drafts and server never show in another's composer.
  @Test func anotherAccountSeesNoneOfIt() async throws {
    let model = await open(try await writer())
    await model.addPictures(Self.picks(1))
    let other = AccountWriter(
      account: Self.post.pubkey, activity: OwnActivityModel(account: Self.post.pubkey), backend: backend)
    #expect(await open(other).pictures.items.isEmpty)
    #expect(await other.pictureServer() == nil)
  }
}
