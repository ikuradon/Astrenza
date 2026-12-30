import AstrenzaCore
import FakeRelay
import Foundation
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import RelayPoolTestSupport
import Store
import StoreCore
import SyncCore
import Synchronization
import Testing

@testable import Sync

/// Fake relays behind the fake transport: each socket the pool opens reaches the `FakeRelay` of its URL when that relay
/// is reachable, and the relay's answers are delivered back in order.
final class RelayNetwork: Sendable {
  struct State: Sendable {
    var relays: [RelayURL: FakeRelay] = [:]
    var unreachable: Set<RelayURL> = []
    /// What a relay answers instead of opening a connection.
    var refusals: [RelayURL: ConnectionEnd] = [:]
    /// Relays whose sockets never open nor close: what is sent to them waits in the pool's queue.
    var silent: Set<RelayURL> = []
    /// Live sockets and the relay each reaches.
    var live: [Int: RelayURL] = [:]
    var handled = 0
  }

  let state = Mutex(State())

  func add(_ relay: FakeRelay) {
    state.withLock { $0.relays[relay.config.url] = relay }
  }

  func setReachable(_ relay: RelayURL, _ reachable: Bool) {
    state.withLock { state in
      if reachable { state.unreachable.remove(relay) } else { state.unreachable.insert(relay) }
    }
  }

  func setRefusal(_ relay: RelayURL, _ refusal: ConnectionEnd?) {
    state.withLock { $0.refusals[relay] = refusal }
  }

  func setSilent(_ relay: RelayURL) {
    state.withLock { _ = $0.silent.insert(relay) }
  }

  func relay(_ url: RelayURL) -> FakeRelay? { state.withLock { $0.relays[url] } }

  /// Stores events on a relay without sending them to its live subscriptions: the next page fetch brings them.
  func store(_ events: [Event], on url: RelayURL) {
    state.withLock { $0.relays[url]?.store(events) }
  }

  /// What one transport action makes the network deliver, on which socket.
  enum Delivery {
    case event(Int, TransportEvent)
  }

  /// The deliveries the actions after the last handled one cause.
  func handleNewActions(_ actions: [FakeTransport.Action]) -> [Delivery] {
    state.withLock { state in
      var deliveries: [Delivery] = []
      while state.handled < actions.count {
        let action = actions[state.handled]
        state.handled += 1
        switch action {
        case .open(let socket, let url):
          deliveries += Self.open(socket, RelayURL(url), in: &state)
        case .send(let socket, let text):
          guard let relay = state.live[socket], var fake = state.relays[relay],
            let message = try? ClientMessage(json: Array(text.utf8))
          else { continue }
          let output = fake.receive(message)
          state.relays[relay] = fake
          deliveries += output.messages.map { .event(socket, .message($0.encoded())) }
          if let code = output.closeCode {
            state.live[socket] = nil
            deliveries.append(.event(socket, .closed(code: code)))
          }
        case .close(let socket, _):
          if let relay = state.live.removeValue(forKey: socket) { state.relays[relay]?.disconnect() }
        case .ping(let socket):
          if state.live[socket] != nil { deliveries.append(.event(socket, .pong)) }
        }
      }
      return deliveries
    }
  }

  /// A socket opens: the relay greets it, or it closes at once when the relay is unreachable; a silent relay's socket
  /// neither opens nor closes.
  private static func open(_ socket: Int, _ relay: RelayURL, in state: inout State) -> [Delivery] {
    guard !state.silent.contains(relay) else { return [] }
    if let refusal = state.refusals[relay] { return [.event(socket, .closed(refusal))] }
    guard !state.unreachable.contains(relay), var fake = state.relays[relay] else {
      return [.event(socket, .closed(code: nil))]
    }
    for (other, url) in state.live where url == relay { state.live[other] = nil }
    let greeting = fake.connect()
    state.relays[relay] = fake
    state.live[socket] = relay
    return [.event(socket, .opened)] + greeting.map { .event(socket, .message($0.encoded())) }
  }

  /// A new event on the relay: stored there and sent to its live subscriptions.
  func publish(_ event: Event, on url: RelayURL) -> [Delivery] {
    state.withLock { state in
      guard var fake = state.relays[url] else { return [] }
      let messages = fake.publish(event)
      state.relays[url] = fake
      guard let socket = state.live.first(where: { $0.value == url })?.key else { return [] }
      return messages.map { .event(socket, .message($0.encoded())) }
    }
  }

  /// A relay that held its REQs answers them now (`FakeRelay.answerHeld`).
  func answerHeld(on url: RelayURL) -> [Delivery] {
    state.withLock { state in
      guard var fake = state.relays[url] else { return [] }
      let messages = fake.answerHeld()
      state.relays[url] = fake
      guard let socket = state.live.first(where: { $0.value == url })?.key else { return [] }
      return messages.map { .event(socket, .message($0.encoded())) }
    }
  }

  /// The relay drops its connection.
  func drop(_ url: RelayURL) -> [Delivery] {
    state.withLock { state in
      guard let socket = state.live.first(where: { $0.value == url })?.key else { return [] }
      state.live[socket] = nil
      state.relays[url]?.disconnect()
      return [.event(socket, .closed(code: nil))]
    }
  }
}

/// A NIP-05 resolver with fixed answers (example hosts only).
final class FakeNIP05Resolver: NIP05Resolving {
  let answers: Mutex<[NIP05Address: NIP05Resolution]>
  let asked = Mutex<[NIP05Address]>([])

  init(_ answers: [NIP05Address: NIP05Resolution] = [:]) {
    self.answers = Mutex(answers)
  }

  func resolve(_ address: NIP05Address) async throws(NIP05LookupError) -> NIP05Resolution {
    asked.withLock { $0.append(address) }
    guard let answer = answers.withLock({ $0[address] }) else { throw .nameNotFound }
    return answer
  }
}

/// The sync shell on fake I/O: manual clocks and timers, the fake transport with fake relays behind it, an in-memory
/// GRDB store and a fake NIP-05 resolver. `settle()` delivers everything the relays answer until nothing moves; time
/// moves only through `advance` (decision 0002, harness rules).
struct SyncTestBed {
  let clock = ManualMonotonicClock()
  let wall: ManualWallClock
  let host: ManualTimerHost
  let transport = FakeTransport()
  let network = RelayNetwork()
  let fetcher = FakeInformationFetcher()
  let store: GRDBStore
  let nip05: FakeNIP05Resolver
  let sync: Sync

  static let unixAtZero: Int64 = 1_700_100_000

  init(
    account: PublicKey, settings: SyncSettings = SyncFixtures.settings, relays: [FakeRelay] = [],
    nip05: [NIP05Address: NIP05Resolution] = [:], store: GRDBStore? = nil, knownListChunk: Int = 500,
    savesPower: @escaping @Sendable () -> Bool = { false },
    adjust: @escaping @Sendable (inout SyncConfig) -> Void = SyncFixtures.adjust
  ) throws {
    wall = ManualWallClock(following: clock, unixMillisecondsAtZero: Self.unixAtZero * 1000)
    host = ManualTimerHost(clock: clock)
    let store = try store ?? GRDBStore()
    self.store = store
    let resolver = FakeNIP05Resolver(nip05)
    self.nip05 = resolver
    for relay in relays { network.add(relay) }
    var environment = SyncEnvironment(
      transport: transport, informationFetcher: fetcher, timerHost: host, monotonicClock: clock, wallClock: wall,
      store: store, nip05: resolver)
    (environment.knownListChunk, environment.savesPower) = (knownListChunk, savesPower)
    sync = Sync(account: account, settings: settings, environment: environment, seed: 1, adjustConfig: adjust)
  }

  var unixNow: Int64 { wall.unixSeconds }

  /// Delivers what the relays answer until no socket action is left unhandled.
  func settle() async {
    for _ in 0..<10_000 {
      await sync.drain()
      let deliveries = network.handleNewActions(transport.actions)
      if deliveries.isEmpty, network.state.withLock({ $0.handled }) == transport.actions.count { return }
      await deliver(deliveries)
    }
    Issue.record("the network did not settle")
  }

  func deliver(_ deliveries: [RelayNetwork.Delivery]) async {
    let sockets = transport.connections
    for case .event(let socket, let event) in deliveries {
      await sockets[socket].deliver(event)
    }
  }

  /// Fires the timers due by then, in order, settling before the first and after each: what is on its way takes no time.
  func advance(by interval: Interval) async {
    await settle()
    let target = clock.now + interval
    while let next = host.nextFiringDeadline, next <= target {
      await host.advance(to: next)
      await settle()
    }
    await host.advance(to: target)
    await settle()
  }

  /// The connections nobody uses any more close (`IdleSessions`).
  func advancePastIdle() async { await advance(by: IdleSessions.stay) }

  func publish(_ event: Event, on relay: RelayURL) async {
    await deliver(network.publish(event, on: relay))
    await settle()
  }

  func drop(_ relay: RelayURL) async {
    await deliver(network.drop(relay))
    await settle()
  }

  func answerHeld(on relay: RelayURL) async {
    await deliver(network.answerHeld(on: relay))
    await settle()
  }

  var state: SyncState {
    get async { await sync.state }
  }

  /// Discovery, then the home sync, settled.
  func discoverAndStart() async {
    await sync.discover()
    await settle()
    await sync.startHome()
    await settle()
  }
}

/// Synthetic accounts, relays and events (R12: throwaway keys, example hosts).
enum SyncFixtures {
  static let account = TestSigner(label: "shell-account")
  static let authors = (0..<4).map { TestSigner(label: "shell-author-\($0)") }
  static let bootA = RelayURL("wss://boot-a.example.com")
  static let bootB = RelayURL("wss://boot-b.example.com")
  static let own = RelayURL("wss://own.example.com")
  static let relayA = RelayURL("wss://relay-a.example.com")
  static let relayB = RelayURL("wss://relay-b.example.com")
  static let relayC = RelayURL("wss://relay-c.example.com")
  static let now = SyncTestBed.unixAtZero

  static var settings: SyncSettings {
    var settings = SyncSettings()
    settings.bootstrapRelays = [bootA.string, bootB.string]
    return settings
  }

  /// Small pages and a one-hour window, so a few events make a gap.
  @Sendable static func adjust(_ config: inout SyncConfig) {
    config.pageLimit = 5
    config.initialWindow = 3600
  }

  static func relay(_ url: RelayURL, _ events: [Event] = [], configure: (inout FakeRelayConfig) -> Void = { _ in })
    -> FakeRelay
  {
    var config = FakeRelayConfig(url: url)
    configure(&config)
    return FakeRelay(config: config, events: events)
  }

  /// The account's kind 0, 3 (following `follows`) and 10002 (reading and writing `own`).
  static func accountEvents(follows: [TestSigner]) -> [Event] {
    [
      account.sign(
        createdAt: now - 5000, kind: 0, content: #"{"name":"shell","picture":"https://example.com/avatar.png"}"#),
      account.sign(createdAt: now - 5000, kind: 3, tags: follows.map { ["p", $0.publicKey.hex] }, content: ""),
      account.sign(createdAt: now - 5000, kind: 10_002, tags: [["r", own.string]], content: ""),
    ]
  }

  /// A kind 10002 naming write relays.
  static func relayList(_ author: TestSigner, write: [RelayURL]) -> Event {
    author.sign(createdAt: now - 4000, kind: 10_002, tags: write.map { ["r", $0.string, "write"] }, content: "")
  }

  /// `count` notes, one every `step` seconds back from `newest`.
  static func notes(_ author: TestSigner, count: Int, newest: Int64 = now - 10, step: Int64 = 30) -> [Event] {
    (0..<count).map { author.sign(createdAt: newest - Int64($0) * step, kind: 1, content: "shell note \($0)") }
  }
}

/// The world most shell tests run in.
enum SyncWorld {
  typealias Fix = SyncFixtures

  static func bobAddress() throws -> NIP05Address { try #require(NIP05Address("bob@names.example.com")) }

  /// Four follows, one per route source: author 0 has a kind 10002 (relay A), author 1 a kind 3 relay map (relay B),
  /// author 2 a verified NIP-05 address (relay C), author 3 nothing (the bootstrap relays).
  static func make(
    notes: [Int: [Event]] = [:], configure: [RelayURL: (inout FakeRelayConfig) -> Void] = [:],
    settings: SyncSettings = Fix.settings, store: GRDBStore? = nil
  ) throws -> SyncTestBed {
    let authors = Fix.authors
    let discovery =
      Fix.accountEvents(follows: authors) + [
        Fix.relayList(authors[0], write: [Fix.relayA]),
        authors[1].sign(
          createdAt: Fix.now - 4000, kind: 3, tags: [],
          content: #"{"\#(Fix.relayB.string)":{"read":false,"write":true}}"#),
        authors[2].sign(createdAt: Fix.now - 4000, kind: 0, content: #"{"nip05":"bob@names.example.com"}"#),
      ]
    func events(_ index: Int) -> [Event] { notes[index] ?? [] }
    let relays = [
      Fix.relay(Fix.bootA, discovery + events(3), configure: configure[Fix.bootA] ?? { _ in }),
      Fix.relay(Fix.bootB, events(3), configure: configure[Fix.bootB] ?? { _ in }),
      Fix.relay(Fix.own, configure: configure[Fix.own] ?? { _ in }),
      Fix.relay(Fix.relayA, events(0), configure: configure[Fix.relayA] ?? { _ in }),
      Fix.relay(Fix.relayB, events(1), configure: configure[Fix.relayB] ?? { _ in }),
      Fix.relay(Fix.relayC, events(2), configure: configure[Fix.relayC] ?? { _ in }),
    ]
    let bob = try bobAddress()
    // The loopback relay (put together at run time for the R12 scrub check) must be left out of the route.
    let resolution = NIP05Resolution(
      address: bob, publicKey: authors[2].publicKey, relays: [Fix.relayC.string, "wss" + "://127.0.0.1"])
    return try SyncTestBed(
      account: Fix.account.publicKey, settings: settings, relays: relays, nip05: [bob: resolution], store: store)
  }

  /// One follow (author 0) who writes to relays A and B, with both budgets set to `budget`: the plan is the account's own
  /// relay plus relays A and B, as far as the budget allows. Relay A may ask for AUTH on reads; both may never answer.
  static func twoRelays(
    budget: Int, authOnA: Bool = false, notes: [Event] = [], neverAnswer: Bool = false, store: GRDBStore? = nil,
    adjust: (inout SyncSettings) -> Void = { _ in }
  ) throws -> SyncTestBed {
    var settings = Fix.settings
    settings.limitsRelays = true
    settings.outboxBudget = budget
    settings.mobileDataBudget = budget
    adjust(&settings)
    let author = Fix.authors[0]
    let discovery =
      Fix.accountEvents(follows: [author]) + [Fix.relayList(author, write: [Fix.relayA, Fix.relayB])]
    let relays = [
      Fix.relay(Fix.bootA, discovery), Fix.relay(Fix.bootB), Fix.relay(Fix.own),
      Fix.relay(Fix.relayA, notes) {
        $0.authRequiredForReads = authOnA
        $0.neverAnswer = neverAnswer
      },
      Fix.relay(Fix.relayB, notes) { $0.neverAnswer = neverAnswer },
    ]
    return try SyncTestBed(account: Fix.account.publicKey, settings: settings, relays: relays, store: store)
  }
}

/// Yields until `condition` holds, and says whether it did. It has no deadline, so how fast the machine runs decides
/// nothing: a regression that never meets the condition runs into the suite's time limit, which cancels the test and
/// ends the wait with an issue (`comment`, if given). The test then returns: an await on the work that never came
/// would not end, and the time limit cancels the test but does not end it.
func spin(
  until condition: () async -> Bool, _ comment: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation
) async -> Bool {
  while !(await condition()) {
    guard !Task.isCancelled else {
      Issue.record(comment ?? "the test was stopped before the condition held", sourceLocation: sourceLocation)
      return false
    }
    await Task.yield()
  }
  return true
}
