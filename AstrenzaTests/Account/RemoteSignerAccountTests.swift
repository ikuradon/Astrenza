import AccountKeys
import CoreImage
import Foundation
import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import RemoteSigner
import SignerCore
import Sync
import Testing

@testable import Astrenza
@testable import TimelineSources

/// An account whose key is in a remote signer (docs/spec.md, "Signing in"), over the app's real connection to a synthetic
/// signer in this process.
@MainActor @Suite(.hangCap)
struct RemoteSignerAccountTests {
  static let account = FixtureData.writerKey.publicKey
  static let post = AccountWriterTests.post

  let backend = FakeBackend()
  let sync = FakeSync()
  var signer: FixtureSigner { backend.remoteSigner }

  static func connect(in backend: FakeBackend) throws {
    let connection = SignerConnection(
      clientKey: TestSigner(label: "signer-client").accountKey, signer: FixtureSigner.own.publicKey,
      relays: [RelayURL("wss://relay.example.com/signer")])
    try backend.connections.save(connection, for: account)
  }

  func isConnected(_ account: PublicKey = account) throws -> Bool {
    try backend.connections.connection(for: account) != nil
  }

  func writer(isConnected: Bool = true) async throws -> AccountWriter {
    backend.timelineStore = FixtureEventStore([Self.post])
    if isConnected { try Self.connect(in: backend) }
    let writer = AccountWriter(
      account: Self.account, activity: OwnActivityModel(account: Self.account), backend: backend,
      now: { 1_700_000_100 })
    await writer.attach(sync)
    return writer
  }

  // MARK: - Connecting

  /// The account is shown first, and nothing is kept before the user confirmed it. The signer comes by its address, on
  /// a relay or on this iPhone, or with the code.
  @Test(arguments: ["relay.example.com%2Fsigner", "127.0.0.1%3A4848", nil])
  func aConnectedSignersAccountOpensAsOneThatWrites(byAddressOn relay: String?) async throws {
    let confirmed = EntryModelTests.Confirmed()
    let model = EntryModel(backend: backend) { confirmed.sessions.append($0) }
    if let relay {
      model.text = signer.bunker(on: relay)
      await model.lookUp()
    } else {
      model.connectSigner()
      let pairing = try #require(model.connecting)
      pairing.start()
      await eventually { signer.hasConnections }
      signer.scan(try #require(pairing.address.flatMap { URL(string: $0) }))
      await eventually { model.connecting == nil }
    }
    await eventually { !backend.syncs.isEmpty }
    #expect(model.text.isEmpty && model.credential?.account == Self.account)
    await (try #require(backend.lastSync)).finishDiscovery(account: Self.account)
    await eventually { if case .found = model.status { true } else { false } }
    #expect(try !isConnected())
    await model.confirm()
    #expect(try isConnected())
    #expect(try !backend.keys.hasKey(for: Self.account))
    let writer = try #require(confirmed.sessions.first).writer
    #expect(writer.signing == .remote)
    try await writer.post("signed elsewhere")
    let event = try #require(await backend.lastSync?.published.first)
    #expect(event.pubkey == Self.account && event.content == "signed elsewhere")
  }

  @Test func theCodeReadsAsTheAddress() async throws {
    let pairing = SignerPairingModel(backend: backend)
    pairing.start()
    await eventually { pairing.address != nil }
    let address = try #require(pairing.address)
    let code = CIImage(cgImage: try #require(QRCode.image(of: address))).samplingNearest()
      .transformed(by: CGAffineTransform(scaleX: 8, y: 8))
    let reader = CIDetector(ofType: CIDetectorTypeQRCode, context: nil)
    let read = reader?.features(in: code).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
    #expect(read == [address])
    pairing.stop()
  }

  @Test func settingsTakeOnlyASignerOfTheirAccount() async throws {
    let other = TestSigner(label: "signer-other").accountKey
    let writer = try await writer(isConnected: false)
    let model = PrivateKeyModel(writer: writer)
    model.connectSigner()
    let pairing = try #require(model.connecting)
    signer.signs(with: other)
    pairing.bunker = signer.bunker
    pairing.connect()
    await eventually { pairing.problem != nil }
    #expect(pairing.problem?.contains("another account") == true && !pairing.isDone && !writer.canWrite)
    #expect(try !isConnected() && !isConnected(other.publicKey))

    signer.signs(with: FixtureData.writerKey)
    pairing.bunker = signer.bunker
    pairing.connect()
    await eventually { pairing.isDone }
    #expect(writer.signing == .remote)
    #expect(await sync.signingAccount == Self.account)
    // The account's own key takes the signer's place, and nothing of the connection stays.
    try await writer.addKey(FixtureData.writerKey)
    #expect(try writer.signing == .key && !isConnected())
  }

  @Test func aDisconnectedSignerIsForgotten() async throws {
    let writer = try await writer()
    #expect(writer.signing == .remote)
    try await writer.removeKey()
    #expect(try !writer.canWrite && !isConnected())
    #expect(await sync.signingAccount == nil)
    await eventually { !signer.hasConnections }
  }

  // MARK: - Writing

  @Test func aRefusalIsToldAndChangesNothing() async throws {
    let writer = try await writer()
    signer.answers { _ in .refuses("not today") }
    await writer.toggleReaction(to: Self.post.id)
    #expect(writer.problem == .signer(.refused("not today")))
    #expect(!writer.activity.isReacted(Self.post.id))
    #expect(await sync.published.isEmpty)
  }

  /// The user switched the account in the signer: the app says so and uses nothing of it.
  @Test func aSignatureOfAnotherAccountIsNotUsed() async throws {
    let writer = try await writer()
    signer.signs(with: TestSigner(label: "signer-other").accountKey)
    await #expect(throws: WriteProblem.signer(.otherAccount)) { try await writer.post("whose is this?") }
    #expect(await sync.published.isEmpty)
    // The connection says it a moment after it refused the signature.
    await eventually { writer.remote.condition == .fails(.otherAccount) }
  }

  @Test func aPostNobodySignsIsSaidToWaitAndStaysADraftWhenGivenUp() async throws {
    let writer = try await writer()
    signer.answers { _ in .nothing }
    let model = ComposerModel(writer: writer, place: .newPost)
    await model.open()
    model.text = "still here"
    let posting = Task { await model.post() }
    await eventually { writer.remote.isWaiting }
    posting.cancel()
    await posting.value
    #expect(!writer.remote.isWaiting && !model.isPosted)
    #expect(await writer.draft(at: .newPost) == "still here")
    #expect(await sync.published.isEmpty)
  }

  /// Each post and each picture is a question of its own, which the composer says before it asks, and then which post it
  /// waits for.
  @Test func aThreadSaysHowOftenTheSignerIsAsked() async throws {
    let writer = try await writer()
    backend.pictures.savePictureServer("pictures.example.com", of: Self.account)
    let signer = signer
    signer.answers { _ in signer.asked.count { $0 == "sign_event" } < 3 ? .signs(after: .zero) : .nothing }
    let model = ComposerModel(writer: writer, place: .newPost)
    await model.open()
    model.text = "one"
    #expect(model.questions == 1)
    model.addPost()
    #expect(model.questions == 1, "an empty post is not sent")
    model.text = "two"
    await model.addPictures(ComposerPicturesTests.picks(1))
    #expect(model.questions == 3)
    let posting = Task { await model.post() }
    await eventually { signer.asked.count { $0 == "sign_event" } == 3 }
    #expect(model.sending == .init(number: 2, count: 2))
    posting.cancel()
    await posting.value
    #expect(!model.isPosted && model.sending == nil)
    #expect(await sync.published.map(\.content) == ["one"])
  }

  // MARK: - A signer that says nothing

  @Test func aSilentSignerHoldsUpNeitherReadingNorTheAccountsRemoval() async throws {
    let muted = try TestSigner(label: "signer-client").accountKey.encryptNIP44("[]", to: Self.account)
    let list = try FixtureData.writerKey.sign(
      EventDraft(kind: 10_000, content: muted, tags: [], createdAt: 1_700_000_000))
    backend.timelineStore = FixtureEventStore([Self.post, list])
    try Self.connect(in: backend)
    signer.isSilent(true)
    backend.accounts = [Self.account, FixtureData.account]
    backend.currentAccount = Self.account
    let model = AppModel(backend: backend)
    await model.launch()
    let session = try #require(model.tabs?.session)
    #expect(try await session.profileInputs() != nil)
    #expect(session.mutes.isPrivatePartUnread || signer.asked.contains("nip44_decrypt"))
    let posting = Task { () -> WriteProblem? in
      do throws(WriteProblem) { try await session.writer.post("never signed") } catch { return error }
      return nil
    }
    await eventually { signer.asked.contains("sign_event") }
    await model.remove(Self.account)
    #expect(await posting.value == .signer(.ended))
    #expect(model.tabs?.session.account == FixtureData.account)
    #expect(try !isConnected())
    await eventually { !signer.hasConnections }
  }

  @Test func thePrivatePartOfTheMuteListIsReadByTheSigner() async throws {
    let items = #"[["word","secret"]]"#
    let content = try FixtureData.writerKey.encryptNIP44(items, to: Self.account)
    let list = try FixtureData.writerKey.sign(
      EventDraft(kind: 10_000, content: content, tags: [], createdAt: 1_700_000_000))
    backend.timelineStore = FixtureEventStore([list])
    try Self.connect(in: backend)
    let session = try AccountSession(account: Self.account, backend: backend)
    await session.start()
    await eventually { session.mutes.privateItems.map(\.value) == ["secret"] }
    #expect(!session.mutes.isPrivatePartUnread)
    await session.stop()
  }
}
