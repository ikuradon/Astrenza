#if DEBUG
  import Foundation
  import NostrKit
  import RelayCore
  import RelayPool
  import Sync
  import SyncCore

  /// Synthetic accounts for the UI tests (debug builds only): no network, no store. Launched with
  /// `-AstrenzaAccountFixture entry` (no account yet), `-AstrenzaAccountFixture entry-pending` (no account yet, and
  /// discovery stays on the account's lists, so the entry's loading card stays up) or `-AstrenzaAccountFixture account`
  /// (one already confirmed).
  /// The NIP-05 address `reader@example.com` names the fixture account; any other address is unknown.
  @MainActor
  final class FixtureAccountBackend: AccountBackend {
    static let launchArgument = "-AstrenzaAccountFixture"
    nonisolated static let address = "reader@example.com"

    var currentAccount: PublicKey?
    private var saved: [PublicKey: SyncSettings] = [:]
    let lifecycle: any ApplicationLifecycleSource = FixtureLifecycle()
    private let holdsDiscovery: Bool

    init(confirmed: Bool, holdsDiscovery: Bool = false) {
      currentAccount = confirmed ? FixtureData.account : nil
      self.holdsDiscovery = holdsDiscovery
    }

    static func fromLaunchArguments(_ arguments: [String] = ProcessInfo.processInfo.arguments) -> FixtureAccountBackend?
    {
      guard let index = arguments.firstIndex(of: launchArgument), arguments.indices.contains(index + 1) else {
        return nil
      }
      let mode = arguments[index + 1]
      return FixtureAccountBackend(confirmed: mode == "account", holdsDiscovery: mode == "entry-pending")
    }

    func resolve(_ entry: String) async throws(AccountEntry.Failure) -> PublicKey {
      try await AccountEntry.resolve(entry, nip05: FixtureNIP05()).0
    }

    func settings(for account: PublicKey) -> SyncSettings { saved[account] ?? SyncSettings() }

    func save(_ settings: SyncSettings, for account: PublicKey) throws { saved[account] = settings }

    func makeSync(account: PublicKey, settings: SyncSettings) throws -> any AccountSync {
      FixtureSync(account: account, holdsDiscovery: holdsDiscovery)
    }

    func discardUnconfirmed(_ account: PublicKey) {}

    func networkPaths() -> AsyncStream<NetworkPathStatus> {
      AsyncStream { $0.yield(NetworkPathStatus(available: true, interfaces: ["wifi"])) }
    }
  }

  struct FixtureNIP05: NIP05Resolving {
    func resolve(_ address: NIP05Address) async throws(NIP05LookupError) -> NIP05Resolution {
      guard "\(address)" == FixtureAccountBackend.address else { throw .nameNotFound }
      return NIP05Resolution(address: address, publicKey: FixtureData.account, relays: [])
    }
  }

  struct FixtureLifecycle: ApplicationLifecycleSource {
    func subscribe() -> LifecycleSubscription {
      LifecycleSubscription(
        changes: AsyncStream { _ in }, snapshot: { LifecycleSnapshot(isForeground: true, after: 0) })
    }
  }

  /// A sync that answers at once with the synthetic states of `FixtureData`, or whose discovery stays on the account's
  /// lists.
  actor FixtureSync: AccountSync {
    private let account: PublicKey
    private let holdsDiscovery: Bool
    private var state = SyncState()
    private var subscribers: [AsyncStream<SyncState>.Continuation] = []

    init(account: PublicKey, holdsDiscovery: Bool = false) {
      self.account = account
      self.holdsDiscovery = holdsDiscovery
    }

    func discover() {
      if holdsDiscovery {
        state.discovery.phase = .running(.account)
      } else {
        state.discovery.phase = .finished
        state.discovery.account = FixtureData.summary(account)
      }
      publish()
    }

    func startHome() {
      FixtureData.home(&state, now: Date())
      publish()
    }

    func resume() {}
    func stop() { for subscriber in subscribers { subscriber.finish() } }
    func setNetworkPath(_ status: NetworkPathStatus) {}
    func setMobileData(_ on: Bool) { state.mobileData = on }

    func states() -> AsyncStream<SyncState> {
      let (stream, continuation) = AsyncStream.makeStream(of: SyncState.self, bufferingPolicy: .bufferingNewest(1))
      subscribers.append(continuation)
      continuation.yield(state)
      return stream
    }

    func follow(lifecycle source: some ApplicationLifecycleSource) -> Task<Void, Never> { Task {} }

    private func publish() {
      for subscriber in subscribers { subscriber.yield(state) }
    }
  }

  /// Synthetic keys, names and example hosts only.
  enum FixtureData {
    static let account = key(1)
    static let relays = ["wss://relay.example.com", "wss://relay.example.org", "wss://relay.example.net"].map(
      RelayURL.init)

    static func key(_ number: Int) -> PublicKey {
      // A lowercase hex number of 64 digits: a synthetic key, never a real account.
      fixed(PublicKey(hex: String(repeating: "0", count: 56) + String(format: "%08x", number)))
    }

    /// A value the fixture writes out itself, so it is always valid.
    static func fixed<Value>(_ value: Value?) -> Value {
      guard let value else { preconditionFailure("an invalid synthetic fixture value") }
      return value
    }

    static func summary(_ account: PublicKey) -> AccountSummary {
      var result = DiscoveryResult(account: account)
      result.follows = (2...121).map(key)
      result.profile = Event(
        id: fixed(EventID(hex: String(repeating: "a", count: 64))), pubkey: account, createdAt: 1_800_000_000,
        kind: 0, tags: [], content: #"{"name":"Example Reader"}"#,
        sig: fixed(Signature(hex: String(repeating: "b", count: 128))))
      for follow in result.follows {
        result.routes[follow] = AuthorRoute(author: follow, relays: relays, source: .relayList)
      }
      return AccountSummary(result)
    }

    static func home(_ state: inout SyncState, now: Date) {
      let follows = (2...121).map(key)
      var plan = OutboxPlan()
      plan.follows = follows
      plan.relays = Array(relays.prefix(2))
      for (offset, author) in follows.enumerated() {
        switch offset {
        case 0..<3: plan.unrouted[author] = .noRoute
        case 3..<8: plan.unrouted[author] = .outsideBudget
        case 8..<10: plan.unrouted[author] = .unreachable
        default: plan.authorsByRelay[relays[offset % 2], default: []].append(author)
        }
      }
      let routes = Dictionary(
        uniqueKeysWithValues: follows.enumerated().map { offset, author in
          (author, AuthorRoute(author: author, relays: relays, source: offset < 100 ? .relayList : .bootstrap))
        })
      state.plan = PlanSummary(plan, routes: routes)
      let unix = Int64(now.timeIntervalSince1970)
      for (index, relay) in relays.enumerated() {
        var diagnostics = RelayDiagnostics()
        diagnostics.authors = plan.authorsByRelay[relay]?.count ?? 0
        diagnostics.link = index < 2 ? .open : .waiting
        diagnostics.events = index < 2 ? 140 + 30 * index : 0
        diagnostics.failures = index < 2 ? 0 : 4
        diagnostics.degradedUntil = index < 2 ? nil : unix + 300
        diagnostics.resumeResults = index < 2 ? [.complete, .gap(unix - 7_200...unix - 3_600)] : []
        state.relays[relay] = diagnostics
      }
      state.notes = [.retention(evicted: 0, shrunkCoverage: 0, sweptRelayRecords: 0)]
    }
  }
#endif
