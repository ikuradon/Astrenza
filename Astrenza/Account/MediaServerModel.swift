import AccountKeys
import Foundation
import HomeTimeline
import MediaServerCore
import NostrKit
import Observation
import Resolvers
import StoreCore

/// The preview server of the account shown (docs/spec.md, "Preview server"): what Settings show and change of it, the
/// one sign-in, and what is wrong with it for longer than a moment. It owns `route`, by which every list and screen of
/// the account loads its pictures. Only `signIn()` asks the account's signer, and only a tap calls that.
@MainActor @Observable
final class MediaServerModel {
  /// What the user may have to do something about.
  enum Trouble: Hashable {
    case fails
    case refuses(MediaServerRefusal)
  }

  /// How a picture weighs that was loaded to compare.
  enum Weight: Hashable {
    case asking
    case known(copy: Int, original: Int)
    /// This device has no post with a picture.
    case noPicture
    case notHandedOver
  }

  @ObservationIgnored let route: PictureRoute
  @ObservationIgnored let writer: AccountWriter
  private(set) var status: PictureRoute.Status
  private(set) var settings: MediaServerSettings
  /// What the server said when it was asked last; nil: not asked yet.
  private(set) var said: MediaServerCheck?
  private(set) var isAsking = false
  private(set) var isSigningIn = false
  private(set) var weight: Weight?
  /// How much came through the server, as it said last; nil when it does not say.
  private(set) var usage: MediaServerUsage?
  /// Why the last tap did nothing, in the words the user reads.
  var problem: String?
  private(set) var trouble: Trouble?
  /// The user put Home's line about it away: it comes back once the server worked and fails again.
  private(set) var isLineRead = false
  /// Without a network a silent server says nothing of itself.
  @ObservationIgnored var isOnline = true {
    didSet { judge() }
  }
  /// Told whenever the lists may load otherwise than before.
  @ObservationIgnored var changed: (@MainActor () async -> Void)?
  @ObservationIgnored private var following: Task<Void, Never>?
  @ObservationIgnored private var signing: Task<Void, Never>?
  @ObservationIgnored private var waiting: Task<Void, Never>?

  private var account: PublicKey { writer.account }
  private var backend: any AccountBackend { writer.backend }

  init(writer: AccountWriter, network: PictureNetwork) {
    self.writer = writer
    route = writer.backend.pictureRoute(for: writer.account, network: network)
    status = route.status
    settings = route.settings
    following = Task { [weak self, statuses = route.statuses()] in
      for await status in statuses { await self?.heard(status) }
    }
  }

  /// The account is left: nothing is asked or kept for it any more, also when a signer answers late.
  func close() {
    for task in [following, signing, waiting] { task?.cancel() }
    route.close()
  }

  /// A Keychain that could not be read on a locked device can be now.
  func appBecameActive() { route.open() }

  // MARK: - The server

  /// Uses the server at `text` from now on, when a preview server answers there.
  func connect(to text: String) async {
    guard !isAsking else { return }
    guard let server = MediaServerAddress(text) else {
      problem = String(
        localized:
          "Not a server's address. It looks like pictures.example.com; IP addresses and local names are refused.")
      return
    }
    (isAsking, problem) = (true, nil)
    defer { isAsking = false }
    do {
      let check = try await route.connect(to: server)
      guard case .answered = check else {
        problem = check.words
        return
      }
      said = check
      keep()
      await askUsage()
    } catch {
      problem = Self.keychainProblem
    }
  }

  /// Asks the server what it says of this phone now.
  func ask() async {
    guard let server = status.server, !isAsking else { return }
    isAsking = true
    defer { isAsking = false }
    let check = await route.check()
    // It may have been disconnected meanwhile.
    guard route.status.server == server else { return }
    said = check
    await askUsage()
  }

  /// Asks how much came through a server that lets this phone in, unless it is an older one that cannot say.
  private func askUsage() async {
    guard case .answered(let answer) = said, answer.isAllowed, answer.tellsUsage, let server = route.status.server
    else {
      usage = nil
      return
    }
    let new = await route.usage()
    if route.status.server == server { usage = new }
  }

  func change(_ edit: (inout MediaServerSettings) -> Void) {
    var new = settings
    edit(&new)
    route.apply(new)
    problem = nil
    if weight != .asking { weight = nil }
    keep()
  }

  func disconnect() {
    signing?.cancel()
    do {
      try route.disconnect()
    } catch {
      problem = Self.keychainProblem
      return
    }
    (said, weight, usage, problem) = (nil, nil, nil, nil)
    keep()
  }

  private func keep() {
    (settings, status) = (route.settings, route.status)
    do {
      try backend.save(settings, for: account)
    } catch {
      problem = String(localized: "This could not be saved on the device. It is forgotten when the app starts again.")
    }
  }

  private static let keychainProblem = String(
    localized: "This device's Keychain did not answer, so nothing was changed. Unlock the device and try again.")

  // MARK: - Signing in

  /// The account's one signature for this phone. The server is asked first: its clock dates what is signed, and nobody
  /// signs for a server that is not there or takes this phone already.
  func signIn() {
    guard !isSigningIn else { return }
    (isSigningIn, problem) = (true, nil)
    signing = Task { [weak self] in
      await self?.askSigner()
      self?.isSigningIn = false
    }
  }

  /// Stops waiting for a signer.
  func cancelSignIn() { signing?.cancel() }

  private func askSigner() async {
    guard let check = await route.check(), !Task.isCancelled else { return }
    said = check
    switch check {
    case .answered(let status) where status.isAllowed || status.person == account: return
    case .answered, .refused(.signIn): break
    case .refused, .notSetUp, .unavailable, .notPublic, .notAPictureServer: return
    }
    guard let draft = route.grantDraft() else { return }
    let grant: Event
    do {
      grant = try await writer.signed(draft)
    } catch {
      if !Task.isCancelled { problem = error.message }
      return
    }
    do {
      guard let check = try await route.signIn(with: grant) else { return }
      said = check
      await askUsage()
    } catch {
      problem = Self.keychainProblem
    }
  }

  /// Who the server knows and does not let in: the account, once it signed in, or this phone. Nil when it lets them in,
  /// or says nothing.
  var notLetIn: PublicKey? {
    switch said {
    case .answered(let status): status.isAllowed ? nil : status.person
    case .refused(.signIn): route.phone
    case .refused, .notSetUp, .unavailable, .notPublic, .notAPictureServer, nil: nil
    }
  }

  /// This phone's key for the server, as whoever runs it writes it on the list. It is no secret.
  var phoneKey: String? { route.phone.flatMap { try? NIP19Entity.npub($0).bech32() } }

  // MARK: - Trying it

  /// Loads one of the newest pictures of the account's posts through the server, to compare it with the original.
  func weigh() async {
    guard weight != .asking, let store = try? backend.timelineStore(for: account) else { return }
    weight = .asking
    let pictures = await Self.newestPictures(in: store)
    var found = pictures.isEmpty ? Weight.noPicture : .notHandedOver
    // The site of one or another may be gone.
    for picture in pictures.prefix(3) {
      guard let bytes = await route.weigh(picture) else { continue }
      found = .known(copy: bytes.copy, original: bytes.original)
      break
    }
    weight = status.server == nil ? nil : found
    // The try counts, too.
    await askUsage()
  }

  @concurrent
  private nonisolated static func newestPictures(in store: any EventStore & Sendable) async -> [String] {
    let events = (try? store.events(matching: Filter(kinds: [1], limit: 300))) ?? []
    return events.lazy.compactMap(HomePost.init(event:)).filter { !$0.isCovered }.flatMap { post -> [String] in
      guard case .media(let media) = post.body else { return [] }
      return media.filter { !$0.isVideo }.map(\.url)
    }
  }

  // MARK: - The one line

  func readLine() { isLineRead = true }

  private func heard(_ status: PictureRoute.Status) async {
    if status != self.status { self.status = status }
    judge()
    await changed?()
  }

  /// A refusal is said at once: only the user can change it. A failure only once it lasted, and still does.
  private func judge() {
    switch status.state {
    case .unknown, .works:
      waiting?.cancel()
      waiting = nil
      if trouble != nil { (trouble, isLineRead) = (nil, false) }
    case .refuses(let reason):
      waiting?.cancel()
      waiting = nil
      if trouble != .refuses(reason) { (trouble, isLineRead) = (.refuses(reason), false) }
    case .fails where !isOnline:
      waiting?.cancel()
      waiting = nil
    case .fails:
      guard trouble != .fails, waiting == nil else { return }
      waiting = Task { [weak self, patience = backend.mediaServers.patience] in
        try? await Task.sleep(for: patience)
        guard !Task.isCancelled else { return }
        await self?.stillFails()
      }
    }
  }

  private func stillFails() async {
    await route.tryAgain()
    guard !Task.isCancelled else { return }
    waiting = nil
    if case .fails = route.status.state { (trouble, isLineRead) = (.fails, false) }
  }
}

extension MediaServerModel.Trouble {
  /// For Home, and under "Preview server" in the settings.
  var line: LocalizedStringResource {
    switch self {
    case .fails: "Your preview server does not work right now"
    case .refuses(.signIn): "Your preview server wants you to sign in again"
    case .refuses(.name): "Your preview server has another address now"
    case .refuses(.notAllowed): "Your preview server does not let you in"
    }
  }
}

extension MediaServerCheck {
  /// Why there are no pictures from the server; nil when it answered as one.
  var words: String? {
    switch self {
    case .answered: nil
    case .refused(.signIn): String(localized: "The sign-in with this server ended.")
    case .refused(.name):
      String(localized: "The server knows itself by another address. Ask whoever runs it for the right one.")
    case .refused(.notAllowed): String(localized: "Whoever runs the server has not let you in yet.")
    case .notSetUp:
      String(
        localized: "Whoever runs the server has not finished setting it up. Its own web page says what is missing.")
    case .unavailable: String(localized: "The server does not answer right now. Try again later.")
    case .notPublic: String(localized: "This address leads into a local network. Only public servers are asked.")
    case .notAPictureServer: String(localized: "There is no preview server at this address.")
    }
  }
}
