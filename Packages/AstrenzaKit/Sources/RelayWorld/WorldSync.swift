import AstrenzaCore
import NostrCrypto
import NostrKit
import RelayCore
import StoreCore
import SyncCore

// Debug builds only (decision 0002, M2b-6b): the debug harness product (`DebugTimelineWorld`) carries this module to
// the test bundles only (`AstrenzaTests`, `AstrenzaUITests`), never to the app target; as a second layer a Release
// build compiles it empty.
#if DEBUG
  /// What the hosted sync and discovery machines did, for the scenario checks.
  public struct SyncRecords: Sendable {
    public var reports: [SyncReport] = []
    /// Every request the sync machine submitted, with its relay.
    public var submitted: [RequestID: RelayURL] = [:]
    public var specs: [RequestID: RequestSpec] = [:]
    public var cancelled: [RequestID] = []
    /// Intervals the store recorded for the sync machine.
    public var recorded: [CoverageInterval] = []
    /// Events of sync requests the store did not write.
    public var unstored: [EventID] = []
    public var retentionRuns = 0
    public var discoveryResult: DiscoveryResult?
    public var nip05Lookups: [PublicKey] = []
    /// What the daily look brought that was new to the store, until it is done, and what each one said at its end.
    var finds: [LearnedRelays.Find] = []
    public var looks: [DailyLook.Kept] = []
    /// What the shell keeps for the next start (`SyncReport.reading`).
    var readSince: Int64?

    public init() {}
  }

  // The world as the shell of SyncCore (decision 0002, harness rules): it carries out the sync and discovery commands on
  // its sessions and store, and feeds back session changes, events (with the ones the store did not write), ends and
  // confirmations through the same deferred queue as its pagers, so the order is deterministic.
  extension World {
    static func isSync(_ id: RequestID) -> Bool { id.raw.hasPrefix("sync-") }
    static func isDiscovery(_ id: RequestID) -> Bool { id.raw.hasPrefix("discovery-") }

    /// Creates the sync machine before the home sync starts, as the shell does, and tells it every session's status:
    /// queries (`syncInput(.query(...))`) run on it until `startSync` starts it.
    public mutating func createSync(config: SyncConfig) {
      sync = SyncMachine(config: config)
      syncStatus = [:]
      for relay in relays { noteStatus(relay) }
      runDeferred()
    }

    /// Starts the home sync, after telling it every session's status: on the machine `createSync` made, else on a new
    /// one with `config`.
    public mutating func startSync(_ setup: SyncSetup, config: SyncConfig) {
      if sync?.account != nil || sync == nil { createSync(config: config) }
      var setup = setup
      setup.readSince = syncRecords.readSince
      deferred.append(.sync(.start(setup)))
      runDeferred()
    }

    /// Starts the discovery plan of the account on the bootstrap relays.
    public mutating func startDiscovery(account: PublicKey, bootstrap: [RelayURL]) {
      discovery = DiscoveryMachine(account: account, bootstrap: bootstrap)
      deferred.append(.discovery(.start))
      runDeferred()
    }

    /// An input from the app to the sync machine (lifecycle, path, resume, gap fill, retention).
    public mutating func syncInput(_ input: SyncInput) {
      deferred.append(.sync(input))
      runDeferred()
    }

    /// Events another part of the app looked up and stored (a profile lookup, M2b-R): verified and written to the store
    /// as the app writes them, outside every sync request.
    public mutating func storeLookedUp(_ events: [Event]) {
      let verified = events.compactMap(VerifiedEvent.init(verifying:))
      if verified.count != events.count { records.violations.append("an unverifiable looked-up event") }
      storing { _ = try $0.insert(verified, from: nil) }
    }

    /// The coverage of the plan's relays as the store holds it.
    public func storedCoverage() throws -> CoverageSnapshot {
      let relays = sync?.plan.relays ?? []
      let kinds = sync?.config.kinds ?? SyncConfig().kinds
      return try CoverageSnapshot.load(from: store, account: World.account, relays: relays, kinds: kinds)
    }

    /// Passes a session's status to the sync machine when it changed.
    mutating func noteStatus(_ relay: RelayURL) {
      guard let session = sessions[relay] else { return }
      let status = RelayStatus(session)
      noteOutboxStatus(relay, status)
      guard sync != nil else { return }
      guard syncStatus[relay] != status else { return }
      syncStatus[relay] = status
      deferred.append(.sync(.relayStatus(relay, status)))
    }

    mutating func runSync(_ input: SyncInput) {
      guard var machine = sync else { return }
      let commands = machine.handle(input, now: clock.now, unixTime: unixNow)
      sync = machine
      for command in commands { executeSync(command) }
    }

    private mutating func executeSync(_ command: SyncCommand) {
      switch command {
      case .submit(let relay, let spec):
        syncRecords.submitted[spec.id] = relay
        syncRecords.specs[spec.id] = spec
        submit(withKnown(spec), to: relay)
      case .cancel(let relay, let id):
        syncRecords.cancelled.append(id)
        input(.cancel(id), to: relay)
      case .recordFilterShape, .recordCompleted, .withdrawCoverage: recordSync(command)
      case .runRetention:
        // The world writes inline, so nothing is ingested while this runs; the coverage is read back as retention left it.
        syncRecords.retentionRuns += 1
        let snapshot = (try? storedCoverage()) ?? CoverageSnapshot(kinds: sync?.config.kinds ?? [])
        deferred.append(.sync(.retentionFinished(undecodableShapes: [], coverage: snapshot)))
      case .scheduleTimer(let timer, let at): clock.schedule(.sync(timer), at: at)
      case .cancelTimer(let timer): clock.cancel(.sync(timer))
      case .look(let people, let since):
        let filter = Filter(authors: people, kinds: DailyLook.postKinds, since: since)
        let wrote = Set(((try? store.events(matching: filter)) ?? []).map(\.pubkey))
        deferred.append(.sync(.look(.quiet(Set(people).subtracting(wrote)))))
      case .report(let report):
        if case .looked(let kept, let isDone) = report { looked(kept, isDone: isDone) }
        if case .reading(let since) = report { syncRecords.readSince = since }
        syncRecords.reports.append(report)
        records.log.append("t=\(clock.now.milliseconds) sync \(Self.describe(report))")
      }
    }

    /// A comparison goes out with what is stored of what it asks for, as in the shell.
    private func withKnown(_ spec: RequestSpec) -> RequestSpec {
      guard spec.operation == .compare, let filter = spec.filters.first else { return spec }
      var spec = spec
      spec.known = (try? store.known(matching: filter)) ?? []
      return spec
    }

    private mutating func recordSync(_ command: SyncCommand) {
      switch command {
      case .recordFilterShape(let relay, let shape):
        storing { try $0.recordFilterShape(shape, relay: relay, account: World.account) }
      case .recordCompleted(let interval):
        storing { try $0.recordCompleted(interval, account: World.account) }
        syncRecords.recorded.append(interval)
        records.completed.append(interval)
        deferred.append(.sync(.coverageRecorded(interval)))
      case .withdrawCoverage(let interval):
        storing { try $0.withdrawCompleted(interval, account: World.account) }
      default: break
      }
    }

    /// A look stopped; at its end it says where people write, as in the shell.
    private mutating func looked(_ kept: DailyLook.Kept, isDone: Bool) {
      syncRecords.looks.append(kept)
      guard isDone, let machine = sync else { return }
      let store = store
      var learned = machine.learnedRelays
      learned.learn(
        from: syncRecords.finds, plan: machine.plan, at: unixNow,
        recent: { author in
          let filter = Filter(authors: [author], kinds: DailyLook.postKinds, since: unixNow - 86_400)
          return ((try? store.events(matching: filter)) ?? []).map(\.id)
        }, holders: { (try? store.relays(seen: $0)) ?? [] })
      syncRecords.finds = []
      deferred.append(.sync(.learned(learned)))
    }

    mutating func runDiscovery(_ input: DiscoveryMachine.Input) {
      guard var machine = discovery else { return }
      let commands = machine.handle(input, now: clock.now)
      discovery = machine
      for command in commands {
        switch command {
        case .submit(let relay, let spec): submit(spec, to: relay)
        case .lookupNIP05(let authors):
          syncRecords.nip05Lookups += authors
          for author in authors { deferred.append(.discovery(.nip05(author, relays: nip05Answers[author]))) }
        case .scheduleTimer, .cancelTimer: continue
        case .finished(let result):
          syncRecords.discoveryResult = result
          records.log.append("t=\(clock.now.milliseconds) discovery finished \(result.follows.count) follows")
        }
      }
    }

    /// A report as one log line, without dictionary order (which differs between processes).
    static func describe(_ report: SyncReport) -> String {
      switch report {
      case .planned(let plan):
        "planned \(plan.relays.map(\.string)) covered \(plan.covered)/\(plan.follows.count)"
      case .live(let relay, let since): "live \(relay) since \(since)"
      case .liveEnded(let relay, let outcome): "live ended \(relay) \(outcome.ends)"
      case .resumed(let relay, let result): "resumed \(relay) \(result)"
      case .rangeStopped(let relay, let range, let stop): "stopped \(relay) \(range) \(stop)"
      case .coverageCut, .liveUnstored, .undecodableCoverageShape: describeCoverage(report)
      case .paused(let reason): "paused \(reason)"
      case .routeCannotServe(let relay, let reason): "cannot serve \(relay) \(reason)"
      case .queryAnswered, .queryEnded, .queryFound: describeQuery(report)
      case .gone, .looked, .reading: describeReach(report)
      }
    }

    private static func describeReach(_ report: SyncReport) -> String {
      switch report {
      case .gone(let relays): "gone \(relays.relays.sorted()) of \(relays.failures.count) that did not open"
      case .reading(let since): since.map { "reading since \($0)" } ?? "not reading"
      case .looked(let kept, let isDone): "looked \(isDone ? "to the end" : "at \(kept.asked.count) relays")"
      default: "\(report)"
      }
    }

    private static func describeQuery(_ report: SyncReport) -> String {
      switch report {
      case .queryAnswered(let id, let answers):
        "\(id) answered by \(answers.answered.sorted()) of \(answers.asked.count)"
      case .queryEnded(let id, let end): "\(id) ended \(end)"
      case .queryFound(let id, let relay, let events): "\(id) found \(events.count) on \(relay)"
      default: "\(report)"
      }
    }

    private static func describeCoverage(_ report: SyncReport) -> String {
      switch report {
      case .coverageCut(let interval, let kept, let unstored):
        "coverage cut \(interval) to \(kept.map(\.description) ?? "nothing") (\(unstored.count) unstored)"
      case .liveUnstored(let relay, let ids): "live unstored \(relay) \(ids.map { String($0.hex.prefix(8)) })"
      case .undecodableCoverageShape(let shape): "undecodable shape \(shape)"
      default: "\(report)"
      }
    }
  }

  /// A store whose event writes fail for chosen events (a full disk, a broken batch): the sync machine must not record
  /// coverage over them. Everything else goes to the wrapped store.
  public struct FailingWritesStore: SyncStore {
    public struct WriteFailed: Error {}

    public var base: any SyncStore
    public var failing: Set<EventID>

    public init(base: any SyncStore, failing: Set<EventID>) {
      self.base = base
      self.failing = failing
    }

    public mutating func insert(_ events: [VerifiedEvent], from relay: RelayURL?) throws -> InsertResult {
      if events.contains(where: { failing.contains($0.id) }) { throw WriteFailed() }
      return try base.insert(events, from: relay)
    }

    public func events(matching filter: Filter) throws -> [Event] { try base.events(matching: filter) }
    public func event(id: EventID) throws -> Event? { try base.event(id: id) }
    public func relays(seen id: EventID) throws -> Set<RelayURL> { try base.relays(seen: id) }
    public func known(matching filter: Filter) throws -> [Negentropy.Item] { try base.known(matching: filter) }
    public mutating func noteSeen(_ ids: [EventID], on relay: RelayURL) throws { try base.noteSeen(ids, on: relay) }

    public mutating func recordFilterShape(_ shape: FilterShape, relay: RelayURL, account: PublicKey) throws {
      try base.recordFilterShape(shape, relay: relay, account: account)
    }

    public func filterShapes(relay: RelayURL, account: PublicKey) throws -> Set<FilterShape> {
      try base.filterShapes(relay: relay, account: account)
    }

    public mutating func recordCompleted(_ interval: CoverageInterval, account: PublicKey) throws {
      try base.recordCompleted(interval, account: account)
    }

    public func completedIntervals(relay: RelayURL, shape: FilterShape, account: PublicKey) throws
      -> [ClosedRange<Int64>]
    {
      try base.completedIntervals(relay: relay, shape: shape, account: account)
    }

    public mutating func withdrawCompleted(_ interval: CoverageInterval, account: PublicKey) throws {
      try base.withdrawCompleted(interval, account: account)
    }
  }
#endif
