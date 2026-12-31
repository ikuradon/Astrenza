import AccountKeys
import AlertCore
import FakeRelay
import Foundation
import HomeTimeline
import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import RemoteSigner
import SignerCore
import Store
import StoreCore
import Sync
import Testing

@testable import Astrenza

/// The look for news while the app is not in front (docs/spec.md, "Notifications"), over fake relays.
@MainActor @Suite(.hangCap)
struct AlertCheckTests {
  let alice = TestSigner(label: "alerts-alice")
  let bob = TestSigner(label: "alerts-bob")
  let carol = TestSigner(label: "alerts-carol")
  let now = Int64(Date.now.timeIntervalSince1970)

  static func relay(
    _ name: String, _ events: [Event] = [], _ change: (inout FakeRelayConfig) -> Void = { _ in }
  ) -> FakeRelay {
    var config = FakeRelayConfig(url: RelayURL("wss://\(name).example.com"))
    change(&config)
    return FakeRelay(config: config, events: events)
  }

  private func mention(_ person: TestSigner, _ secondsAgo: Int64 = 60) -> Event {
    carol.sign(createdAt: now - secondsAgo, kind: 1, tags: [["p", person.publicKey.hex]], content: "hello")
  }

  /// A backend on these relays, with an account that reads there and wants notifications since an hour ago.
  func backend(
    _ files: LiveAccountBackendTests, _ network: AnsweringRelays, keys: any AccountKeyStore = InMemoryAccountKeyStore(),
    connections: any SignerConnectionStore = InMemorySignerConnectionStore(), path: NetworkPathStatus = .wifi,
    lifecycle: any ApplicationLifecycleSource = FixtureLifecycle()
  ) throws -> LiveAccountBackend {
    LiveAccountBackend(
      defaults: try #require(UserDefaults(suiteName: files.suite)), directory: files.directory, caches: files.caches,
      keys: keys, connections: connections, wallets: files.wallets, vaults: files.vaults,
      environment: network.environment, paths: FakePaths(path), lifecycle: lifecycle)
  }

  func add(_ account: TestSigner, reading relays: [FakeRelay], to backend: LiveAccountBackend) throws {
    backend.currentAccount = account.publicKey
    let tags: [NostrKit.Tag] = relays.map { ["r", $0.config.url.string] }
    let list = account.sign(createdAt: now - 9_000, kind: 10_002, tags: tags, content: "")
    _ = try backend.store(for: account.publicKey).insert([try #require(VerifiedEvent(verifying: list))], from: nil)
    try #require(AlertBooks(backend: backend).book(of: account.publicKey, at: now - 3_600) != nil)
  }

  func look(
    _ backend: LiveAccountBackend, _ limits: AlertCheck.Limits = .init()
  ) async -> [(account: PublicKey, events: [EventID])] {
    let found = Recorded<[(PublicKey, [EventID])]>([])
    await AlertCheck(backend: backend, app: { nil }, limits: limits, now: { [now] in now })
      .run { found.value.append(($0, $1.map(\.event))) }
    return found.value.map { (account: $0.0, events: $0.1) }
  }

  /// One relay of Alice's never answers and another refuses; Bob's turn comes all the same.
  @Test func aLookAsksEveryRelayOnceAndEndsInTime() async throws {
    let files = LiveAccountBackendTests()
    defer { files.cleanUp() }
    let (forAlice, forBob) = (mention(alice), mention(bob))
    let answers = Self.relay("answers", [forAlice])
    let silent = Self.relay("silent", [forAlice]) { $0.neverAnswer = true }
    let refuses = Self.relay("refuses", [forAlice]) { $0.refuseAllReason = "blocked: members only" }
    let other = Self.relay("other", [forBob])
    let network = AnsweringRelays([answers, silent, refuses, other])
    let backend = try backend(files, network)
    try add(alice, reading: [answers, silent, refuses], to: backend)
    try add(bob, reading: [other], to: backend)

    let limits = AlertCheck.Limits(account: .seconds(2), asking: .seconds(20), all: .seconds(25))
    let clock = ContinuousClock()
    let start = clock.now
    let found = await look(backend, limits)
    #expect(clock.now - start < .seconds(15))
    #expect(found.map(\.account) == [alice.publicKey, bob.publicKey])
    #expect(found.map(\.events) == [[forAlice.id], [forBob.id]])
    for relay in [answers, silent, refuses, other] {
      #expect(network.relay(relay.config.url)?.reqCount == 1, "\(relay.config.url.string)")
    }
    let book = AlertBooks(backend: backend).book(of: alice.publicKey, at: now)
    #expect(book?.askedAt == now)
  }

  /// The one asked longest ago comes first, and after the last limit nobody is asked.
  @Test func anAccountWithoutATurnIsFirstAtTheNextLook() async throws {
    let files = LiveAccountBackendTests()
    defer { files.cleanUp() }
    let (first, second) = (Self.relay("first", [mention(alice)]), Self.relay("second", [mention(bob)]))
    let network = AnsweringRelays([first, second])
    let backend = try backend(files, network)
    try add(alice, reading: [first], to: backend)
    try add(bob, reading: [second], to: backend)
    AlertBooks(backend: backend).change(alice.publicKey, at: now) { $0.asked(at: now - 10) }
    #expect(await look(backend, .init(asking: .zero)).isEmpty)
    #expect(network.opened == [])
    #expect(await look(backend).map(\.account) == [bob.publicKey, alice.publicKey])
  }

  /// Nobody opened the app since: the look itself has to know that a mute ended meanwhile, or that it was paused.
  @Test(arguments: [true, false])
  func aMuteThatEndedOrIsPausedLetsTheNewsThrough(isPaused: Bool) async throws {
    let files = LiveAccountBackendTests()
    defer { files.cleanUp() }
    let news = mention(alice)
    let own = Self.relay("own", [news])
    let backend = try backend(files, AnsweringRelays([own]))
    try add(alice, reading: [own], to: backend)
    var mute = MuteItem(kind: .person, value: carol.publicKey.hex, until: now + 1)
    func keep() throws {
      try backend.mutes(for: alice.publicKey).saveMuteItems(MuteItem.storedForm(of: [mute]), of: alice.publicKey)
    }
    try keep()
    #expect(await look(backend).isEmpty)
    if isPaused { mute.isPaused = true } else { mute.until = now }
    try keep()
    #expect(await look(backend).map(\.events) == [[news.id]])
  }

  enum Credential: CaseIterable { case here, locked, withASigner }

  /// A relay that wants to know who is reading gets the account's own key, if the phone holds it and is unlocked. The
  /// other relays bring their replies in any case.
  @Test(arguments: Credential.allCases)
  func onlyAKeyThatCanBeReadHereSignsIn(credential: Credential) async throws {
    let files = LiveAccountBackendTests()
    defer { files.cleanUp() }
    let (open, hidden) = (mention(alice, 60), mention(alice, 90))
    let anybody = Self.relay("anybody", [open])
    let members = Self.relay("members", [hidden]) { $0.authRequiredForReads = true }
    let network = AnsweringRelays([anybody, members])
    let keys = LockableKeyStore(locked: credential == .locked)
    let connections = InMemorySignerConnectionStore()
    if credential == .withASigner {
      // Nobody answers there: a look that asked would wait for it.
      let connection = SignerConnection(
        clientKey: .oneTime(), signer: bob.publicKey, relays: [RelayURL("wss" + "://127.0.0.1:4848")])
      connections.save(connection, for: alice.publicKey)
    } else {
      try keys.keep(alice.accountKey)
    }
    let backend = try backend(files, network, keys: keys, connections: connections)
    try add(alice, reading: [anybody, members], to: backend)
    let found = await look(backend, .init(account: .seconds(3)))
    #expect(found.map(\.events) == [credential == .here ? [open.id, hidden.id] : [open.id]])
    let signedIn = network.relay(members.config.url)?.authEventsReceived.map(\.pubkey)
    #expect(signedIn == (credential == .here ? [alice.publicKey] : []))
  }

  /// Low Data Mode, and an account whose relays nobody knows yet.
  @Test func withoutARightToAskNothingIsAsked() async throws {
    let files = LiveAccountBackendTests()
    defer { files.cleanUp() }
    let relay = Self.relay("anybody", [mention(alice)])
    let network = AnsweringRelays([relay])
    let backend = try backend(
      files, network, path: NetworkPathStatus(available: true, interfaces: ["wifi"], isConstrained: true))
    try add(alice, reading: [relay], to: backend)
    #expect(await look(backend).isEmpty)
    let online = try self.backend(files, network)
    online.currentAccount = bob.publicKey
    AlertBooks(backend: online).change(alice.publicKey, at: now) { book in
      var choices = book.choices
      choices.isOn = false
      book.choose(choices, at: now)
    }
    #expect(await look(online).isEmpty)
    #expect(network.opened == [])
  }
}
