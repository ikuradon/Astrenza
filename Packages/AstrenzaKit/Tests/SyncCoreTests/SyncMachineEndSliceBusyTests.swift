import AstrenzaCore
import NostrKit
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// A slice of the end never waits beside other work and never makes it wait (decision 0002, "End slices"). Each trace
/// here once left a user's load, a retention or a timer waiting for a slice: a retention asked for while a slice pages,
/// a slice asked while a retention waits, a two-slot relay whose stream takes a slot, a session replaced and timers due
/// while a tap runs, a relay in back-off left out of a slice, and a request a slice could share with a tap. Each now
/// shows the other work going out at once and the slice busy. Also: refusals stay until the slice's outcome read them,
/// a costly path stops it before a replan, and one-slot relays' streams go out once.
struct SyncMachineEndSliceBusyTests {
  typealias Fix = SyncFixtures
  typealias Rules = SyncMachineEndSliceRuleTests

  static let otherGap = GapFillRequest((EndWorld.lowest + 1)...(EndWorld.lowest + 600))

  /// The fetches sent to the relay after the first `mark` commands.
  static func fetches(_ world: EndWorld, after mark: Int, to relay: RelayURL = Fix.relayA) -> [RequestSpec] {
    world.driver.commands[mark...].compactMap { command in
      if case .submit(relay, let spec) = command, spec.mode == .fetch { spec } else { nil }
    }
  }

  /// The slice ended busy when it was asked: no request, the position where it was.
  static func endedBusyUnsent(_ world: inout EndWorld, _ number: Int = 1) -> [String] {
    guard let result = world.take(number) else { return ["the slice did not end when it was asked"] }
    var problems: [String] = []
    if result.outcome != .waiting(.busy) { problems.append("outcome \(result.outcome)") }
    if result.sent { problems.append("it sent") }
    if world.loader.askedDownTo != nil { problems.append("the position moved") }
    return problems
  }

  // MARK: - Retention

  /// The slice's first page is out when a retention is asked for, then the user taps another gap or pulls: the slice
  /// stops in the retention's input, so the retention runs at once, and the input that finishes it sends the user's
  /// load. The slice ends busy, as sent, its position unmoved.
  @Test(arguments: [false, true])
  func aRetentionAskedWhileASlicePagesRunsAtOnce(_ pull: Bool) throws {
    var world = Rules.busyWorld(nil)
    world.driver.send(.loadOlder(try world.loader.askNext(lowest: world.lowest)))
    let first = try #require(Rules.firstPending(world.driver))
    let mark = world.driver.commands.count
    world.driver.send(.requestRetention)
    #expect(world.driver.commands[mark...].contains(.runRetention), "the retention runs at once")
    #expect(world.driver.cancelled.contains(first))
    if pull {
      world.advance(60)
      world.driver.send(.resume)
    } else {
      world.driver.send(.fillGap(Self.otherGap))
    }
    let release = world.driver.commands.count
    world.driver.send(.retentionFinished(undecodableShapes: [], coverage: world.driver.machine.coverage))
    #expect(!Self.fetches(world, after: release).isEmpty, "the user's load went out when the retention finished")
    let ended = world.take(1)
    let result = try #require(ended)
    #expect(result.outcome == .waiting(.busy))
    #expect(result.sent)
    #expect(world.loader.askedDownTo == nil)
  }

  /// Author 0 on relay A, author 1 on relay B; relay B pages a tap, so a retention asked for waits. A slice asked then
  /// ends busy at once; a profile query held before it, or a tap of the slice's seconds after it, is all relay A gets
  /// when the retention ran.
  @Test(arguments: [false, true])
  func aSliceAskedWhileARetentionWaitsLeavesRelayAToTheUser(_ queryFirst: Bool) throws {
    let onlyB = (Fix.now - 14_400)...(Fix.now - 10_801)
    var world = EndWorld([0: [Fix.relayA], 1: [Fix.relayB]], covered: [.init(0, Fix.relayA, onlyB)])
    world.driver.relayEvents[Fix.relayA] = EndWorld.notes(0, count: 20, step: 300)
    world.driver.autoAnswer = false
    world.driver.send(.fillGap(GapFillRequest(onlyB)))
    #expect(world.driver.pending.values.allSatisfy { $0.relay == Fix.relayB } && !world.driver.pending.isEmpty)
    world.driver.send(.requestRetention)
    let request = try world.loader.askNext(lowest: world.lowest)
    let slice = request.slice(unixNow: world.driver.unix)
    if queryFirst {
      world.driver.send(
        .query(
          .start(
            QueryID(1), QueryFixtures.spec(since: slice.lowerBound, until: slice.upperBound),
            lists: QueryFixtures.lists(), coverage: ShapeCoverage())))
    }
    world.driver.send(.loadOlder(request))
    let problems = Self.endedBusyUnsent(&world)
    #expect(problems.isEmpty, "\(problems)")
    if !queryFirst { world.driver.send(.fillGap(GapFillRequest(slice))) }
    while let id = Rules.firstPending(world.driver) { world.driver.answer(id) }
    let release = world.driver.commands.count
    world.driver.send(.retentionFinished(undecodableShapes: [], coverage: world.driver.machine.coverage))
    #expect(!Self.fetches(world, after: release).isEmpty || queryFirst, "the tap went out")
    #expect(world.driver.machine.sliceFills.isEmpty)
  }

  // MARK: - Slots

  /// Relay A has two slots and its live stream takes one; the slice's page takes the other when the user taps another
  /// gap: in that input the tap is submitted and the slice's page cancelled. Replayed into a request machine that keeps
  /// the relay's two slots, the tap's REQ is on the wire before any answer.
  @Test func aTapOnATwoSlotRelayWithAStreamGoesOutAtOnce() throws {
    var world = EndWorld([0: [Fix.relayA]], information: RelayInformation(maxSubscriptions: 2))
    world.driver.relayEvents[Fix.relayA] = EndWorld.notes(0, count: 20, step: 300)
    world.driver.autoAnswer = false
    let live = try #require(world.driver.machine.relays[Fix.relayA]?.live)
    let stream = try #require(world.driver.live[live]?.spec)
    let start = world.driver.commands.count
    world.driver.send(.loadOlder(try world.loader.askNext(lowest: world.lowest)))
    let slicePage = try #require(Rules.firstPending(world.driver))
    let mark = world.driver.commands.count
    world.driver.send(.fillGap(Self.otherGap))
    let tap = try #require(Self.fetches(world, after: mark).first)
    #expect(world.driver.cancelled.contains(slicePage))
    var relay = RequestMachine()
    _ = relay.handle(.information(RelayInformation(maxSubscriptions: 2)), now: .zero)
    _ = relay.handle(.connected, now: .zero)
    var wire: [[Filter]] = []
    // The start's pages were answered: only the stream holds a slot when the slice is asked.
    for case .send(.req(_, let filters)) in relay.handle(.submit(stream), now: .zero) { wire.append(filters) }
    for command in world.driver.commands[start...] {
      let input: RequestInput
      switch command {
      case .submit(Fix.relayA, let spec): input = .submit(spec)
      case .cancel(Fix.relayA, let id): input = .cancel(id)
      default: continue
      }
      for case .send(.req(_, let filters)) in relay.handle(input, now: .zero) { wire.append(filters) }
    }
    #expect(wire.contains(tap.filters), "the tap's REQ is on the wire")
  }

  // MARK: - Timers and sessions

  enum WhileTheTapRuns: CaseIterable { case sessionReplaced, timersDue }

  /// A tap of another gap pages relay A when the slice is asked: the slice ends busy at once. Relay A's session is
  /// replaced and the tap drained, or the tap is asked again and its timers come due one after another: the slice never
  /// sends and keeps no range or timer.
  @Test(arguments: WhileTheTapRuns.allCases)
  func aSliceAskedBesideATapEndsBusyAtOnce(_ trace: WhileTheTapRuns) throws {
    var world = Rules.busyWorld(nil)
    world.driver.send(.fillGap(Self.otherGap))
    let mark = world.driver.commands.count
    world.driver.send(.loadOlder(try world.loader.askNext(lowest: world.lowest)))
    let problems = Self.endedBusyUnsent(&world)
    #expect(problems.isEmpty, "\(problems)")
    switch trace {
    case .sessionReplaced:
      world.advance(10)
      world.driver.send(.sessionReplaced(Fix.relayA))
      world.advance(10)
      while let id = Rules.firstPending(world.driver) { world.driver.answer(id) }
    case .timersDue:
      for (wait, again) in [(100, true), (20, true), (100, false), (20, false)] {
        world.advance(Int64(wait))
        Rules.fireDue(&world)
        if again { world.driver.send(.fillGap(Self.otherGap)) }
      }
    }
    #expect(world.driver.machine.sliceFills.isEmpty)
    #expect(!world.driver.machine.endSlices.isLoading)
    let sliceSeconds = Self.fetches(world, after: mark).filter { spec in
      spec.filters.contains { ($0.until ?? .max) < EndWorld.lowest + 1 }
    }
    #expect(sliceSeconds.isEmpty, "no request below the lowest post shown")
  }

  // MARK: - A relay in back-off

  /// Author 0 on relay A, author 1 on relay B. A slice whose relay B closes leaves B in back-off; then the user taps the
  /// next slice's seconds, a retention is asked for, and the next slice is asked while the tap pages: it ends busy,
  /// unsent, the position where the first slice left it, never answered without a request.
  @Test func aSliceLeftWithARelayInBackoffNeverAnswersUnsent() throws {
    var world = EndWorld([0: [Fix.relayA], 1: [Fix.relayB]])
    world.fail(Fix.relayB)
    guard world.step() != nil else {
      Issue.record("the first slice did not end")
      return
    }
    world.heal(Fix.relayB)
    #expect(world.driver.machine.endSlices.backsOff(Fix.relayB, at: world.driver.now))
    let moved = world.loader.askedDownTo
    world.driver.autoAnswer = false
    let request = try world.loader.askNext(lowest: world.lowest)
    world.driver.send(.fillGap(GapFillRequest(request.slice(unixNow: world.driver.unix))))
    world.driver.send(.requestRetention)
    world.driver.send(.loadOlder(request))
    while let id = Rules.firstPending(world.driver) { world.driver.answer(id, ends: [.timedOut]) }
    world.driver.send(.retentionFinished(undecodableShapes: [], coverage: world.driver.machine.coverage))
    let ended = world.take(2)
    let result = try #require(ended)
    #expect(result.outcome == .waiting(.busy))
    #expect(!result.sent)
    #expect(world.loader.askedDownTo == moved)
  }

  // MARK: - A request a tap could share

  /// A retention is asked for, then the user taps a slice's seconds on relay A and the slice is asked: the slice ends
  /// busy at once, so when the retention finishes the tap's request is the tap's alone, and its CLOSED backs no relay
  /// off for the slices.
  @Test func aSliceAskedWhileATapIsHeldSharesNothing() throws {
    var world = Rules.busyWorld(nil)
    let request = try world.loader.askNext(lowest: world.lowest)
    world.driver.send(.requestRetention)
    world.driver.send(.fillGap(GapFillRequest(request.slice(unixNow: world.driver.unix))))
    world.driver.send(.loadOlder(request))
    let problems = Self.endedBusyUnsent(&world)
    #expect(problems.isEmpty, "\(problems)")
    world.driver.send(.retentionFinished(undecodableShapes: [], coverage: world.driver.machine.coverage))
    let tap = try #require(Rules.firstPending(world.driver))
    #expect(Rules.sliceRequests(world.driver, on: Fix.relayA).isEmpty)
    world.driver.send(.meteredPath(true))
    world.driver.answer(tap, ends: [.closed(RelayReason("error: too many subscriptions"))])
    #expect(!world.driver.machine.endSlices.backsOff(Fix.relayA, at: world.driver.now))
  }
}

extension SyncMachineEndSliceBusyTests {
  // MARK: - Refusals

  /// Relay A closes the slice's request and the transport sends it again; 64 gap fills of covered seconds, which page
  /// nothing and so leave the slice running, end before the request is answered: the slice's refusal is still there
  /// when it ends, and relay A backs off.
  @Test func aRefusalOutlivesTheStopLogsPruning() throws {
    var world = Rules.busyWorld(nil)
    world.driver.send(.loadOlder(try world.loader.askNext(lowest: world.lowest)))
    let id = try #require(Rules.firstPending(world.driver))
    world.driver.send(.requestClosed(Fix.relayA, id, RelayReason("error: too many subscriptions")))
    for index in 0..<64 {
      let second = Fix.now - 3000 + Int64(index)
      world.driver.send(.fillGap(GapFillRequest(second...second)))
    }
    while let next = Rules.firstPending(world.driver) { world.driver.answer(next) }
    #expect(world.take(1) != nil)
    #expect(world.driver.machine.endSlices.backsOff(Fix.relayA, at: world.driver.now))
  }

  // MARK: - Without a slice

  /// Relay A's stream is served at T; at T+180 a gap fill is closed and sent again by the transport, then the app goes to
  /// the background and comes back a second later. The report changes nothing without a slice: the commands are those of
  /// the same run without it, and the resume begins one second above T.
  @Test func aRetriedCloseWithoutASliceChangesNothing() throws {
    func run(reportsClose: Bool) throws -> (commands: [SyncCommand], back: Int) {
      var (driver, live) = try SyncMachineLiveCoverageTests.started()
      driver.autoAnswer = false
      driver.send(.streamServed(Fix.relayA, live))
      driver.unix += 180
      let later = driver.now + .seconds(180)
      driver.now = later
      driver.send(.fillGap(GapFillRequest((Fix.now - 7200)...(Fix.now - 3601))))
      let fetch = try #require(driver.pending.keys.first)
      if reportsClose {
        driver.send(.requestClosed(Fix.relayA, fetch, RelayReason("error: too many subscriptions")))
      }
      driver.send(.background)
      driver.unix += 1
      let back = driver.now + .seconds(1)
      driver.now = back
      let mark = driver.commands.count
      driver.send(.foreground)
      return (driver.commands, mark)
    }
    let without = try run(reportsClose: false)
    let with = try run(reportsClose: true)
    #expect(with.commands == without.commands)
    let resume = with.commands[with.back...].compactMap { command -> Filter? in
      guard case .submit(Fix.relayA, let spec) = command, spec.mode == .fetch else { return nil }
      return spec.filters.first
    }.first
    #expect(resume?.since == Fix.now + 1)
  }

  // MARK: - A costly path

  /// Authors 0 on relay A, which covers the slice, and 1 on relay B, which pages it; mobile data mode, whose plan keeps
  /// one relay, comes on after B's first page: the slice is stopped before the replan drops B, so it waits for mobile
  /// data mode, the position stays, and B keeps what its answered page proved.
  @Test func mobileDataStopsTheSliceBeforeTheReplan() throws {
    var config = Fix.config
    config.budget.isLimited = true
    config.budget.mobileData = 1
    let slice = (EndWorld.lowest - 3600)...EndWorld.lowest
    var world = EndWorld(
      [0: [Fix.relayA], 1: [Fix.relayB]], covered: [.init(0, Fix.relayA, slice)], config: config, answers: false)
    world.driver.relayEvents[Fix.relayB] = EndWorld.notes(1, count: 20, step: 60)
    world.driver.send(.loadOlder(try world.loader.askNext(lowest: world.lowest)))
    let first = try #require(Rules.firstPending(world.driver))
    world.driver.answer(first)
    let proven = (world.driver.relayEvents[Fix.relayB] ?? []).filter { world.driver.stored.contains($0.id) }
      .map(\.createdAt).min()
    world.driver.send(.mobileData(true))
    #expect(!world.driver.machine.plan.relays.contains(Fix.relayB), "the replan dropped relay B")
    while let id = Rules.firstPending(world.driver) { world.driver.answer(id) }
    let ended = world.take(1)
    let result = try #require(ended)
    #expect(result.outcome == .waiting(.mobileData))
    #expect(world.loader.askedDownTo == nil)
    let oldest = try #require(proven)
    let covered = world.driver.machine.coverage.covered(Fix.authors[1].publicKey, on: Fix.relayB)
    #expect(covered.contains { $0.contains(oldest + 1) && $0.contains(slice.upperBound) })
  }

  // MARK: - Streams of one-slot relays

  /// Authors 0 on relay A and 1 on relay B, both one-slot; two slices asked at once, relay A drained before relay B:
  /// each relay's stream is cancelled once and sent again once, after the second slice.
  @Test func twoQueuedSlicesOnTwoOneSlotRelaysBounceEachStreamOnce() throws {
    var world = EndWorld(
      [0: [Fix.relayA], 1: [Fix.relayB]], information: RelayInformation(maxSubscriptions: 1), answers: false)
    let streams = [Fix.relayA, Fix.relayB].compactMap { world.driver.machine.relays[$0]?.live }
    #expect(streams.count == 2)
    let first = try world.loader.askNext(lowest: world.lowest)
    let mark = world.driver.commands.count
    world.driver.send(.loadOlder(first))
    world.driver.send(.loadOlder(EndSliceRequest(through: first.through - first.span - 1, span: 3600)))
    for relay in [Fix.relayA, Fix.relayB, Fix.relayA, Fix.relayB] {
      while let id = world.driver.pending.filter({ $0.value.relay == relay }).keys.min(by: {
        $0.description < $1.description
      }) {
        world.driver.answer(id)
      }
    }
    while let id = Rules.firstPending(world.driver) { world.driver.answer(id) }
    let after = world.driver.commands[mark...]
    for relay in [Fix.relayA, Fix.relayB] {
      let sent = after.filter { if case .submit(relay, let spec) = $0 { spec.mode == .stream } else { false } }
      let cancelled = after.filter { if case .cancel(relay, let id) = $0 { streams.contains(id) } else { false } }
      #expect(sent.count == 1, "\(relay) stream sent \(sent.count) times")
      #expect(cancelled.count <= 1, "\(relay) stream cancelled \(cancelled.count) times")
    }
    #expect(world.driver.machine.endSlices.results.count == 2)
  }
}
