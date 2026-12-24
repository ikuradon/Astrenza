import AccountKeys
import Foundation
import HomeTimeline
import MediaServerCore
import NostrKit
import RelayCore
import RelayPool
import ResolverCore
import Resolvers
import SignerCore
import Sync
import Testing

@testable import Astrenza
@testable import TimelineSources

/// The account's preview server (docs/spec.md, "Preview server"), over the real route and a made-up server in this
/// process. The account's signer is a remote one, which writes down what it was asked.
@MainActor @Suite(.hangCap)
struct MediaServerModelTests {
  static let account = FixtureData.writerKey.publicKey
  static let photo = "https://media.example.com/hills.jpg"

  let backend = FakeBackend()
  let server = FixtureMediaServer(.accounts, patience: .zero)
  var signatures: Int { backend.remoteSigner.asked.count { $0 == "sign_event" } }

  init() throws {
    try RemoteSignerAccountTests.connect(in: backend)
    backend.mediaServers = server.parts
  }

  /// As a launch makes it.
  private func model(_ account: PublicKey = Self.account, network: PictureNetwork = .wifi) -> MediaServerModel {
    let writer = AccountWriter(account: account, activity: OwnActivityModel(account: account), backend: backend)
    return MediaServerModel(writer: writer, network: network)
  }

  private func signedIn() async -> MediaServerModel {
    let model = model()
    await model.connect(to: " https://Pictures.example.com/ ")
    model.signIn()
    await eventually { !model.isSigningIn }
    return model
  }

  /// A cache whose sites hand over nothing, so that a picture there came through the server.
  private func pictures() -> ImageCache {
    ImageCache(pixelSizes: ImageCache.appPixelSizes, directory: nil) { (_, _) -> Data? in nil }
  }

  private func isLetIn(_ model: MediaServerModel) -> Bool {
    if case .answered(let status) = model.said { status.isAllowed && status.person == Self.account } else { false }
  }

  @Test func theAccountSignsOnceAndNeverAgain() async throws {
    let model = model()
    await model.connect(to: FixtureMediaServer.address)
    let phone = try #require(model.route.phone)
    #expect(model.notLetIn == phone && model.phoneKey?.hasPrefix("npub1") == true)
    #expect(signatures == 0, "only the tap asks the signer")
    model.signIn()
    // A second tap meanwhile.
    model.signIn()
    await eventually { !model.isSigningIn }
    #expect(isLetIn(model) && model.problem == nil && signatures == 1)
    // Another one finds that the server lets the account in.
    model.signIn()
    await eventually { !model.isSigningIn }

    #expect(await pictures().loadOutcome(Self.photo, .media, by: model.route) == .ready)
    server.becomes(.silent)
    for _ in 0..<4 { #expect(await pictures().loadOutcome(Self.photo, .media, by: model.route) == .failed) }
    await eventually { model.trouble == .fails }
    model.close()

    // The next launch, on a server that lets nobody in any more, and then does again.
    server.becomes(.list)
    let next = self.model()
    #expect(await pictures().loadOutcome(Self.photo, .media, by: next.route) == .failed)
    await eventually { next.trouble == .refuses(.notAllowed) }
    await next.ask()
    server.becomes(.accounts)
    await next.ask()
    await eventually { next.trouble == nil }
    #expect(await pictures().loadOutcome(Self.photo, .media, by: next.route) == .ready)
    #expect(isLetIn(next) && next.route.phone == phone)
    #expect(server.requests.last?.person == Self.account && signatures == 1)
  }

  /// A signer that says no, or whose user stops waiting: nothing is kept, and the server stays connected.
  @Test func aSignInThatDoesNotHappenChangesNothing() async throws {
    let model = model()
    await model.connect(to: FixtureMediaServer.address)
    backend.remoteSigner.answers { _ in .refuses("no") }
    model.signIn()
    await eventually { !model.isSigningIn }
    #expect(model.problem != nil && !isLetIn(model))
    backend.remoteSigner.answers { _ in .nothing }
    model.signIn()
    await eventually { signatures == 2 }
    model.cancelSignIn()
    await eventually { !model.isSigningIn }
    #expect(model.problem == nil && model.status.server != nil)
    #expect(server.signIns.signIn(for: Self.account)?.grant == nil)
  }

  /// The settings show what came through once the server lets the account in, and the totals to its owner alone.
  @Test func theSettingsSayHowMuchCameThrough() async throws {
    let model = model()
    await model.connect(to: FixtureMediaServer.address)
    #expect(model.usage == nil && !server.requests.contains { $0.what == "usage" })
    model.signIn()
    await eventually { !model.isSigningIn }
    let usage = try #require(model.usage)
    #expect(MediaServerUsageSections.words(usage.today) == "38 MB instead of 410 MB")
    #expect(usage.leftToday == 462_000_000 && usage.total == nil)
    server.becomes(.own)
    await model.ask()
    #expect(model.usage?.leftToday == nil && model.usage?.total?.sentToday == 121_000_000)
    model.disconnect()
    #expect(model.usage == nil)
  }

  @Test func whatIsNoPictureServerIsNotKept() async {
    let model = model()
    await model.connect(to: "localhost")
    #expect(model.problem != nil && server.requests.isEmpty)
    server.becomes(.silent)
    await model.connect(to: FixtureMediaServer.address)
    #expect(model.problem != nil && model.status.server == nil && model.settings.server == nil)
  }

  /// The settings survive a launch; Disconnect forgets the server with the sign-in, and a launch after it does not know
  /// it either.
  @Test func disconnectForgetsTheServerAndTheSignIn() async throws {
    let first = await signedIn()
    first.change { ($0.strengthOnWiFi, $0.asksSite) = (.medium, false) }
    first.close()
    let next = model()
    #expect(next.settings.strengthOnWiFi == .medium && !next.settings.asksSite)
    #expect(next.status.server?.name == FixtureMediaServer.address)
    next.disconnect()
    #expect(next.status.server == nil && next.said == nil)
    #expect(server.signIns.signIn(for: Self.account) == nil)
    #expect(model().status.server == nil)
  }

  /// A failure is said once it lasted, not without a network, and once: put away, it comes back only after the server
  /// worked again.
  @Test func homeSaysOnceWhatIsWrong() async throws {
    let model = await signedIn()
    #expect(model.trouble == nil)
    model.isOnline = false
    server.becomes(.silent)
    for _ in 0..<4 { _ = await pictures().loadOutcome(Self.photo, .media, by: model.route) }
    await eventually { model.status.state == .fails }
    for _ in 0..<20 { await Task.yield() }
    #expect(model.trouble == nil)
    model.isOnline = true
    await eventually { model.trouble == .fails }
    #expect(!model.isLineRead)
    model.readLine()
    await model.ask()
    #expect(model.trouble == .fails && model.isLineRead)
    server.becomes(.accounts)
    await model.ask()
    await eventually { model.trouble == nil }
    #expect(!model.isLineRead)
  }

  /// The day's amount is used up. The server still answers the settings that it lets the account in, which must not take
  /// the line away again and again.
  @Test func homeSaysThatNoPicturesComeWhileTheStatusIsGood() async throws {
    let model = await signedIn()
    server.becomes(.usedUp)
    #expect(await pictures().loadOutcome(Self.photo, .media, by: model.route) == .failed)
    await eventually { model.trouble == .fails }
    await model.ask()
    for _ in 0..<20 { await Task.yield() }
    #expect(isLetIn(model) && model.trouble == .fails)
  }

  // MARK: - The session

  /// Uses a server that lets everybody in, as the settings of `account` had it before.
  private func connect(_ account: PublicKey) throws {
    server.becomes(.open)
    var settings = MediaServerSettings()
    settings.server = FixtureMediaServer.address
    try backend.save(settings, for: account)
  }

  /// Through the server the lists' pictures wait for no tap on mobile data, in Low Data Mode they do, and the lists hear
  /// of a server that does not take this phone any more without a change of the network.
  @Test func theListsHearWhetherPicturesWait() async throws {
    try connect(Self.account)
    let session = try AccountSession(account: Self.account, backend: backend)
    await session.start()
    let sync = try #require(backend.lastSync)
    backend.send(.cellular)
    await eventually { await sync.paths.count == 1 }
    #expect(await sync.mobileData == [true])
    #expect(await sync.picturesWait == [false])
    backend.send(.lowData)
    await eventually { await sync.paths.count == 2 }
    #expect(await sync.picturesWait == [false, true])
    backend.send(.cellular)
    await eventually { await sync.paths.count == 3 }
    server.becomes(.list)
    #expect(await pictures().loadOutcome(Self.photo, .media, by: session.mediaServer.route) == .failed)
    await eventually { await sync.picturesWait == [false, true, false, true] }
    #expect(await sync.mobileData == [true, true, true, true])

    await session.stop()
    let asked = server.requests.count
    _ = await pictures().loadOutcome(Self.photo, .media, by: session.mediaServer.route)
    #expect(server.requests.count == asked, "nothing goes out for an account that was left")
  }

  /// The account menu shows every account: each picture goes by the sign-in of whose it is, or to its own site.
  @Test func eachAccountsPictureGoesByItsOwnSignIn() async throws {
    let (other, without) = (FixtureData.key(2), FixtureData.key(3))
    for account in [Self.account, other] { try connect(account) }
    backend.accounts = [Self.account, other, without]
    backend.currentAccount = Self.account
    let urls = [Self.account, other, without].map { "https://media.example.com/\($0.hex.suffix(8)).jpg" }
    for (account, url) in zip(backend.accounts, urls) {
      backend.entries[account] = AccountListEntry(account: account, picture: url)
    }
    let sites = FixtureDownloads()
    let saved = ResolverDisplay.shared.images
    defer { ResolverDisplay.shared.images = saved }
    ResolverDisplay.shared.images = ImageCache(pixelSizes: ImageCache.appPixelSizes, directory: nil) {
      await sites.ask($0, $1)
    }
    let model = AppModel(backend: backend)
    await model.launch()
    let session = try #require(model.tabs?.session)
    let sync = try #require(backend.syncs.first)
    await sync.finishDiscovery(account: Self.account)
    await eventually { session.homeStarts == 1 }
    backend.send(.wifi)
    await eventually { await !sync.paths.isEmpty }
    await model.refreshAccounts()
    await eventually { await sites.asked.count == 1 && server.requests.count == 2 }
    for (account, url) in zip([Self.account, other], urls) {
      let phone = try #require(server.signIns.signIn(for: account)?.phone)
      #expect(server.requests.filter { $0.what == url }.map(\.person) == [phone])
    }
    #expect(await sites.asked == [urls[2]])
    #expect(signatures == 0)
  }
}

private actor FixtureDownloads {
  private(set) var asked: [String] = []

  func ask(_ url: URL, _: Int) -> ImageCache.Download {
    asked.append(url.absoluteString)
    return .failed
  }
}
