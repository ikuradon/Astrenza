import AstrenzaCore
import FakeRelay
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import SyncCore

// Debug builds only (decision 0002, M2b-6b): the debug harness product (`DebugTimelineWorld`) carries this module to
// the test bundles only (`AstrenzaTests`, `AstrenzaUITests`), never to the app target; as a second layer a Release
// build compiles it empty.
#if DEBUG
  /// One relay of a world: its fake relay and how the client treats it.
  public struct WorldRelaySetup: Sendable {
    public var config: FakeRelayConfig
    public var events: [Event]
    public var policy: ConnectionPolicy
    public var auth: AuthContext
    /// What the simulated user answers when asked to authenticate to this relay (nil: never answers).
    public var userAnswer: AuthAnswer?
    /// The relay refuses connections.
    public var unreachable = false
    /// What it answers instead of opening a connection.
    public var refusal: ConnectionEnd?
    /// A connection to it neither opens nor fails.
    public var hangs = false
    /// How long it takes to answer each event it is sent, one after the other.
    public var publishDelay = Interval.zero

    public init(
      config: FakeRelayConfig, events: [Event] = [], policy: ConnectionPolicy = .keep,
      auth: AuthContext = AuthContext(isOwnRelay: true, hasSigner: true), userAnswer: AuthAnswer? = nil
    ) {
      self.config = config
      self.events = events
      self.policy = policy
      self.auth = auth
      self.userAnswer = userAnswer
    }
  }

  /// A timer of the world: a relay session's, a hosted machine's, or a by-id lookup wave's deadline.
  public enum WorldTimer: Hashable, Sendable {
    case session(RelayURL, SessionTimer)
    case sync(SyncTimer)
    case outbox
    case noteLookup(Int)
  }

  /// Something in flight between the client and a relay, or back to the client from outside RelayCore.
  enum WorldMessage: Hashable, Sendable {
    case toRelay(ClientMessage)
    case toClient(RelayMessage)
    case opened
    case closed(ConnectionEnd)
    case pong
    case input(SessionInput)
  }

  /// The deterministic world loop (decision 0002, harness rules): single-threaded, virtual time, one message queue, N
  /// fake relays, the RelayCore sessions, pagers and a store written synchronously by the loop (the in-memory store, or
  /// on macOS the GRDB store with an in-memory database). Every message crosses the wire as JSON through the NostrKit
  /// codec and is logged; events are verified before they reach the store. The same seed gives the same log, byte for
  /// byte.
  public struct World {
    struct Queued {
      let deliverAt: Instant
      let sequence: Int
      let relay: RelayURL
      let generation: Int
      let message: WorldMessage
    }

    public internal(set) var clock = ManualClock<WorldTimer>()
    public internal(set) var sessions: [RelayURL: RelaySession] = [:]
    public internal(set) var fakes: [RelayURL: FakeRelay] = [:]
    /// A store whose value shares its database (the GRDB store) is shared by copies of the world: run one copy.
    public internal(set) var store: any SyncStore
    public internal(set) var records = WorldRecords()
    public var pagers: [RangePager] = []
    /// Page caps the relays were shown to cut at; seeds later pagers.
    public internal(set) var pageCaps = ObservedPageCaps()
    /// Pagers whose proven cap was already recorded.
    var provedRecorded: Set<Int> = []
    var setups: [RelayURL: WorldRelaySetup] = [:]
    var queue: [Queued] = []
    var sequence = 0
    var random: SeededRandom
    var lastDelivery: [String: Instant] = [:]
    var transportOpen: Set<RelayURL> = []
    var pagerOfRequest: [RequestID: PagerPiece] = [:]
    var pageEvents: [RequestID: [Event]] = [:]
    var requestNumber = 0
    /// Connection number per relay: messages of an earlier connection are dropped on delivery.
    var generation: [RelayURL: Int] = [:]
    /// The connection through which nothing passes any more, by its number.
    var deadSockets: [RelayURL: Int] = [:]
    /// The app's ledger, as every pool asks it.
    var ledger = ConnectionLedger()
    var attempting: Set<RelayURL> = []
    var openedAt: [RelayURL: Instant] = [:]
    var answeredSinceOpen: Set<RelayURL> = []
    var deferred: [Deferred] = []
    /// How deep `runDeferred` runs within itself.
    var deferredDepth = 0
    var depth = 0
    let signer: TestSigner?
    /// The account the world syncs for (coverage is kept per account).
    public static let account = TestSigner(label: "world-account").publicKey
    /// The home sync and the discovery plan the world hosts (SyncCore), and what they did.
    public internal(set) var sync: SyncMachine?
    public internal(set) var discovery: DiscoveryMachine?
    public internal(set) var syncRecords = SyncRecords()
    /// The by-id lookups the world hosts (`lookUpNotes`), and how they ended.
    public internal(set) var notes = WorldNotes()
    /// What the account wrote and the world sends (`outbox(_:)`), and when each relay took what.
    public internal(set) var outbox = OutboxMachine()
    var outboxStatus: [RelayURL: RelayStatus] = [:]
    public internal(set) var taken: [RelayURL: [(event: EventID, at: Instant)]] = [:]
    /// What the simulated NIP-05 lookups answer (the verified document's relays); a key without an entry fails.
    public var nip05Answers: [PublicKey: [String]] = [:]
    /// The status last passed to the sync machine per relay.
    var syncStatus: [RelayURL: RelayStatus] = [:]
    /// A cap on processed steps, so a loop that never settles fails instead of hanging.
    public var stepLimit = 200_000
    var steps = 0

    public var relays: [RelayURL] { sessions.keys.sorted() }

    public init(
      seed: UInt64, relays: [WorldRelaySetup], signer: TestSigner? = TestSigner(label: "world-account"),
      store: any SyncStore = InMemoryStore()
    ) {
      random = SeededRandom(seed: seed)
      self.store = store
      self.signer = signer
      for (index, setup) in relays.enumerated() {
        let url = setup.config.url
        setups[url] = setup
        fakes[url] = FakeRelay(config: setup.config, events: setup.events)
        sessions[url] = RelaySession(
          relay: url, account: World.account, policy: setup.policy, auth: setup.auth,
          random: random.fork(UInt64(index) + 1))
        input(.information(setup.config.information), to: url)
      }
    }

    // MARK: - Driving

    /// Feeds an input to a relay's session now and carries out its commands.
    public mutating func input(_ input: SessionInput, to relay: RelayURL) {
      guard var session = sessions[relay] else { return }
      let before = session.connection.failures
      let commands = session.handle(input, now: clock.now, unixTime: unixNow)
      sessions[relay] = session
      checkBackoff(relay, before: before, after: session.connection.failures, input: input, commands: commands)
      depth += 1
      for command in commands { execute(command, relay: relay) }
      noteStatus(relay)
      depth -= 1
      if depth == 0 { runDeferred() }
    }

    /// Every session gets the input, in relay order.
    public mutating func broadcast(_ input: SessionInput) {
      for relay in relays { self.input(input, to: relay) }
    }

    /// A new request id, unique in this world.
    public mutating func nextRequestID(_ prefix: String) -> RequestID {
      requestNumber += 1
      return RequestID("\(prefix)-\(requestNumber)")
    }

    public mutating func submit(_ spec: RequestSpec, to relay: RelayURL) {
      if sessions[relay] == nil { records.violations.append("\(spec.id) submitted to \(relay), which has no session") }
      records.submitted[spec.id] = spec.mode
      for filter in spec.filters {
        storing { try $0.recordFilterShape(filter.shape, relay: relay, account: Self.account) }
      }
      input(.submit(spec), to: relay)
    }

    /// Starts paging a filter on a relay; returns the pager's index.
    @discardableResult
    public mutating func startPager(relay: RelayURL, filter: Filter, until: Int64, pageLimit: Int) -> Int {
      let requests = sessions[relay]?.requests ?? RequestMachine()
      pagers.append(
        RangePager(
          relay: relay, filter: filter, until: until, pageLimit: pageLimit, limits: requests.limits,
          learned: requests.learned, knownCap: pageCaps.cap(relay: relay, now: clock.now)))
      let index = pagers.count - 1
      runPager(index, pagers[index].handle(.start))
      runDeferred()
      return index
    }

    /// A new event appears on a relay (published by someone else).
    public mutating func relayPublishes(_ event: Event, on relay: RelayURL) {
      guard var fake = fakes[relay] else { return }
      let messages = fake.publish(event)
      fakes[relay] = fake
      guard transportOpen.contains(relay) else { return }
      for message in messages { enqueue(.toClient(message), relay: relay, direction: "in") }
    }

    /// Processes queued messages (moving the clock to each delivery time and firing timers due on the way) until the
    /// queue is empty and no timer is due now. Returns false when the step cap was hit.
    @discardableResult
    public mutating func drain() -> Bool {
      while steps < stepLimit {
        steps += 1
        let next = queue.first
        if let timerDeadline = clock.nextDeadline, timerDeadline <= (next?.deliverAt ?? clock.now) {
          fireNextTimer()
          continue
        }
        guard let next else { return true }
        queue.removeFirst()
        _ = clock.advance(to: next.deliverAt)  // No timer is due before it (checked above).
        deliver(next)
      }
      records.violations.append("step limit \(stepLimit) reached at \(clock.now)")
      return false
    }

    /// Runs to `instant`: drains, fires timers in order with a drain after each, and leaves the clock there.
    @discardableResult
    public mutating func run(until instant: Instant) -> Bool {
      guard drain() else { return false }
      while let deadline = clock.nextDeadline, deadline <= instant {
        fireNextTimer()
        guard drain() else { return false }
      }
      _ = clock.advance(to: instant)
      return drain()
    }

    @discardableResult
    public mutating func run(for interval: Interval) -> Bool {
      run(until: clock.now + interval)
    }

    private mutating func fireNextTimer() {
      switch clock.popNext(notAfter: .init(milliseconds: .max)) {
      case .session(let relay, let timer): input(.timer(timer), to: relay)
      case .sync(let timer): syncInput(.timer(timer))
      case .outbox: outbox(.timer)
      case .noteLookup(let lookup):
        deferred.append(.noteExpired(lookup))
        runDeferred()
      case nil: return
      }
    }

    // MARK: - Configuration during a run

    public mutating func setUnreachable(_ unreachable: Bool, relay: RelayURL) {
      setups[relay]?.unreachable = unreachable
    }

    public mutating func reconfigure(_ relay: RelayURL, _ change: (inout FakeRelayConfig) -> Void) {
      fakes[relay].map { fake in
        var fake = fake
        change(&fake.config)
        fakes[relay] = fake
      }
    }

    /// Drops a relay's connection from the relay side (as a relay restart would).
    public mutating func relayDrops(_ relay: RelayURL, code: Int? = 1006) {
      guard transportOpen.contains(relay) else { return }
      fakes[relay]?.disconnect()
      transportOpen.remove(relay)
      enqueue(.closed(ConnectionEnd(code: code)), relay: relay, direction: "in")
    }

    // MARK: - Queue

    mutating func enqueue(
      _ message: WorldMessage, relay: RelayURL, direction: String, after delay: Interval = .zero
    ) {
      if message.belongsToConnection, isDead(relay) { return }
      let channel = "\(relay.string) \(direction)"
      let latency = delay + .milliseconds(random.int64(in: 5...80))
      let earliest = clock.now + latency
      let deliverAt = max(earliest, lastDelivery[channel] ?? earliest)
      lastDelivery[channel] = deliverAt
      sequence += 1
      let item = Queued(
        deliverAt: deliverAt, sequence: sequence, relay: relay, generation: generation[relay, default: 0],
        message: message)
      let index =
        queue.firstIndex { ($0.deliverAt, $0.sequence) > (item.deliverAt, item.sequence) } ?? queue.endIndex
      queue.insert(item, at: index)
    }
  }

  /// What happened in a world run, for the scenario checks.
  public struct WorldRecords: Sendable {
    /// Every wire message and connection change, in order: `t=<ms> <relay> <direction> <bytes>`.
    public var log: [String] = []
    public var submitted: [RequestID: RequestMode] = [:]
    /// `<relay> <subscription id>` to the requests and mode it carried when its REQs were sent.
    public var subscriptionOwners: [String: [RequestID]] = [:]
    public var subscriptionModes: [String: RequestMode] = [:]
    /// Per request, in order: `event <id>`, `caught-up`, `finished`.
    public var requestTrail: [RequestID: [String]] = [:]
    public var outcomes: [RequestID: RequestOutcome] = [:]
    public var diagnostics: [RelayURL: [RelayDiagnostic]] = [:]
    public var health: [RelayURL: [String]] = [:]
    public var learned: [RelayURL: LearnedLimits] = [:]
    public var askedUser: [RelayURL] = []
    /// AUTH questions on screen (asked, not yet answered or withdrawn), and the most open at once per relay.
    public var openPrompts: Set<AuthPrompt> = []
    public var mostOpenPrompts: [RelayURL: Int] = [:]
    public var cannotServe: [RelayURL] = []
    public var authenticated: [RelayURL] = []
    public var completed: [CoverageInterval] = []
    public var stalls: [RelayURL: [PagerStall]] = [:]
    public var noticesReceived: [RelayURL: Int] = [:]
    /// Every publish report per event, in order (true: accepted).
    public var published: [EventID: [Bool]] = [:]
    /// Checks made while running (backoff resets); empty when everything held.
    public var violations: [String] = []

    public var logText: String { log.joined(separator: "\n") }
  }
#endif
