import AccountKeys
import Foundation
import MediaServerCore
import NostrCrypto
import NostrKit
import ResolverCore
import Synchronization

/// The way one account's pictures and link previews take to this phone: through its preview server or from their own
/// sites, by the settings, the network and how it goes with the server (docs/spec.md, "Preview server";
/// docs/decisions/0010).
///
/// One for each account that is open. Every list, the account menu and the full screen load that account's pictures by
/// it (`ImageCache.loadOutcome(_:_:by:mayDownload:tapped:)`), and the lists its link previews
/// (`LinkPreviewLoader.preview(_:by:tapped:)`), so none goes out with another account's sign-in, not during a switch
/// either. It asks no signer, ever: `signIn(with:)` takes what the user's tap had signed.
public final class PictureRoute: Sendable {
  /// What the app shows of it and tells the lists.
  public struct Status: Hashable, Sendable {
    /// Nil: there is no server.
    public let server: MediaServerAddress?
    public let state: MediaServerState
    /// `waitsForTap` goes to the lists through `Sync.setMobileData(_:picturesWait:)`.
    public let loading: PictureLoading
  }

  private struct Current {
    var settings: MediaServerSettings
    var network: PictureNetwork
    /// Nil without a server, and while the Keychain cannot be read.
    var client: MediaServerClient?
    var isClosed = false
    var told: Status?
    var readers: [Int: AsyncStream<Status>.Continuation] = [:]
    var nextReader = 0

    var status: Status {
      let server = settings.server.flatMap(MediaServerAddress.init)
      let state = client?.serverState ?? (server == nil ? .unknown : .fails)
      return Status(
        server: server, state: state, loading: PictureLoading(network: network, settings: settings, state: state))
    }
  }

  private let account: PublicKey
  private let store: any MediaServerSignInStore
  private let environment: MediaServerEnvironment
  private let current: Mutex<Current>

  /// `settings`: as the app kept them for `account`. It asks nobody until a picture loads.
  public init(
    account: PublicKey, settings: MediaServerSettings, network: PictureNetwork, store: any MediaServerSignInStore,
    environment: MediaServerEnvironment
  ) {
    self.account = account
    self.store = store
    self.environment = environment
    current = Mutex(Current(settings: settings, network: network))
    open()
  }

  public var status: Status { current.withLock { $0.status } }

  /// `status` now, then every new one.
  public func statuses() -> AsyncStream<Status> {
    let (stream, continuation) = AsyncStream.makeStream(of: Status.self, bufferingPolicy: .bufferingNewest(1))
    let number = current.withLock { current in
      current.nextReader += 1
      current.readers[current.nextReader] = continuation
      continuation.yield(current.status)
      if current.isClosed { continuation.finish() }
      return current.nextReader
    }
    continuation.onTermination = { [weak self] _ in self?.current.withLock { $0.readers[number] = nil } }
    return stream
  }

  /// For the app to keep, after `connect(to:)`, `disconnect()` and `apply(_:)`.
  public var settings: MediaServerSettings { current.withLock { $0.settings } }

  /// Takes the strengths and whether the original sites are asked. The server is changed by `connect(to:)` alone.
  public func apply(_ settings: MediaServerSettings) {
    current.withLock { current in
      let server = current.settings.server
      current.settings = settings
      current.settings.server = server
    }
    publish()
  }

  /// The network path changed, or what the user set for mobile data. Called for every new path: a silence of before
  /// says nothing about this one.
  public func setNetwork(_ network: PictureNetwork) {
    let client = current.withLock { current in
      current.network = network
      return current.client
    }
    client?.networkChanged()
    publish()
  }

  // MARK: - The server and the sign-in

  /// Reads the sign-in again when the Keychain refused it (a launch on a locked device): for when the app comes to the
  /// front. A phone that has none for the server that is set makes a key, which the server then does not know.
  public func open() {
    let server = current.withLock { $0.client == nil && !$0.isClosed ? $0.settings.server : nil }
    guard let server = server.flatMap(MediaServerAddress.init) else { return }
    do {
      if let kept = try store.signIn(for: account), kept.server == server { return use(kept) }
      let new = MediaServerSignIn(server: server)
      try store.save(new, for: account)
      use(new)
    } catch {
      publish()
    }
  }

  /// Asks a server what it says of this phone, without the account's name, and uses it from then on when it answers as
  /// a preview server; else everything stays as it was. The key of a server used before is forgotten. The Keychain may
  /// still have one for this server when the app was deleted and installed again: whoever runs the server may have it on
  /// the list, so it is used, without the grant that went with it.
  public func connect(to server: MediaServerAddress) async throws(AccountKeyError) -> MediaServerCheck {
    guard !current.withLock({ $0.isClosed }) else { return .unavailable }
    if let client = client(of: server) { return await client.check() }
    let kept = try? store.signIn(for: account)
    let signIn = kept.flatMap { $0.server == server ? $0.withoutGrant : nil } ?? MediaServerSignIn(server: server)
    let client = makeClient(signIn)
    let check = await client.check()
    guard case .answered = check, !current.withLock({ $0.isClosed }) else { return check }
    try store.save(signIn, for: account)
    replaceClient(client) { $0.settings.server = server.name }
    return check
  }

  /// This phone's key for the server, for whoever runs it. Nil without one.
  public var phone: PublicKey? { client?.signIn.phone }

  /// Asks the server that is set again. Nil without one.
  public func check() async -> MediaServerCheck? { await client?.check() }

  /// Finds out whether a server that failed still does: nobody else asks while the lists have nothing to load. By the
  /// last picture or page, or by the status where they wait for a tap.
  public func tryAgain() async {
    let client = client
    if status.loading.waitsForTap { _ = await client?.check() } else { await client?.tryAgain() }
  }

  /// What the account signs when the user taps "Sign in", dated by the server's clock: ask the server first. Nil
  /// without a server.
  public func grantDraft() -> EventDraft? { client.map { $0.signIn.grantDraft(now: $0.serverNow) } }

  /// Keeps the grant the account signed, and asks the server what it says now. Nil when it is no grant for the server
  /// that is set by now: nothing is kept.
  public func signIn(with grant: Event) async throws(AccountKeyError) -> MediaServerCheck? {
    // Without a client also once the account is left: a signer may take minutes.
    guard let old = client, let signIn = old.signIn.with(grant: grant, of: account) else { return nil }
    try store.save(signIn, for: account)
    let client = makeClient(signIn, clock: old.clock)
    replaceClient(client)
    return await client.check()
  }

  /// Forgets the server with this phone's key and the grant. When the Keychain refuses, everything stays.
  public func disconnect() throws(AccountKeyError) {
    try store.remove(for: account)
    replaceClient(nil) { $0.settings.server = nil }
  }

  /// The account is left or goes away: nothing is asked by this route or kept for it any more.
  public func close() {
    let readers = current.withLock { current in
      defer { current.readers = [:] }
      (current.isClosed, current.client) = (true, nil)
      return current.readers.values.map { $0 }
    }
    for reader in readers { reader.finish() }
  }

  /// What a picture weighs through the server and at its own site, for the settings. Nil when the server did not hand
  /// it over or say so.
  public func weigh(_ address: String) async -> (copy: Int, original: Int)? {
    guard case .server(let strength) = status.loading.onTap.first,
      let picture = MediaServerPicture(address: address, fit: .inside, side: 1_320, strength: strength),
      case .copy(let copy) = await copy(of: picture, maximumSize: ImageCache.maximumCopy(.media), insists: true),
      let original = copy.originalBytes
    else { return nil }
    return (copy.bytes.count, original)
  }

  /// How much came through the server, for the settings. Nil without one, and when it does not say.
  public func usage() async -> MediaServerUsage? { await client?.usage() }

  // MARK: - Pictures and pages

  /// Where a picture or a linked page is asked for now, one place after the other. Nowhere once the account is left,
  /// whose list may be on the screen a moment longer.
  func sources(tapped: Bool) -> [PictureLoading.Source] {
    current.withLock { current in
      guard !current.isClosed else { return [] }
      let loading = current.status.loading
      return tapped ? loading.onTap : loading.byItself
    }
  }

  /// Whether the picture's or the page's own site may still be asked, now that the server was: losing the Wi-Fi is itself
  /// what makes the server's answer fail, and on mobile data no site is asked without a tap.
  func stillAsksSite(tapped: Bool) -> Bool { sources(tapped: tapped).contains(.site) }

  func copy(of picture: MediaServerPicture, maximumSize: Int, insists: Bool) async -> MediaServerClient.Answer {
    await client?.copy(of: picture, maximumSize: maximumSize, insists: insists) ?? .failed
  }

  func preview(of url: String, insists: Bool) async -> LinkPreviewLoader.Outcome {
    guard let page = MediaServerPage(address: url) else { return .failed }
    return await client?.preview(of: page, insists: insists) ?? .failed
  }

  /// Whether the server may be asked for something nobody tapped.
  var asksServer: Bool {
    sources(tapped: false).contains { if case .server = $0 { true } else { false } }
  }

  /// What the server knows of pictures ahead of them, which is nothing without one: no other site is asked for that.
  func facts(of pictures: [String]) async -> [String: PictureFacts] {
    guard asksServer, let pictures = MediaServerPictures(addresses: pictures) else { return [:] }
    return await client?.facts(of: pictures) ?? [:]
  }

  // MARK: -

  private var client: MediaServerClient? { current.withLock { $0.client } }

  private func client(of server: MediaServerAddress) -> MediaServerClient? {
    client.flatMap { $0.signIn.server == server ? $0 : nil }
  }

  private func makeClient(_ signIn: MediaServerSignIn, clock: MediaServerClock = MediaServerClock())
    -> MediaServerClient
  {
    MediaServerClient(signIn, clock: clock, environment: environment) { [weak self] in self?.publish() }
  }

  private func use(_ signIn: MediaServerSignIn) { replaceClient(makeClient(signIn)) }

  private func replaceClient(_ client: MediaServerClient?, _ change: (inout Current) -> Void = { _ in }) {
    current.withLock { current in
      guard !current.isClosed else { return }
      current.client = client
      change(&current)
    }
    publish()
  }

  /// Under the lock, so that a reader's last one is the newest.
  private func publish() {
    current.withLock { current in
      let status = current.status
      guard status != current.told else { return }
      current.told = status
      for reader in current.readers.values { reader.yield(status) }
    }
  }
}
