import AstrenzaCore
import NostrKit
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// A slice of the end that waits for other loads instead of cancelling anything (decision 0002, "End slices"): the input
/// that frees its relay ends it or sends what waited, a request it shares with a tap counts for it, a part complete
/// without a request answers nothing, refusals stay until its outcome read them, a costly path stops it before a
/// replan, one-slot relays' streams go out once, and its requests stay within its pager's pages.
struct SyncMachineEndSliceWaitTests {
  typealias Fix = SyncFixtures
  typealias Rules = SyncMachineEndSliceRuleTests

  static let otherGap = GapFillRequest((EndWorld.lowest + 1)...(EndWorld.lowest + 600))

  /// The slice has a result, or a request of its own out, or a range with a timer: never none of them.
  static func notStranded(_ world: EndWorld, _ number: Int = 1) -> Bool {
    let machine = world.driver.machine
    if machine.endSlices.results[number] != nil { return true }
    let slices = machine.sliceFills
    return machine.ranges.values.contains { $0.timed && !slices.isDisjoint(with: $0.fills) }
  }

  // MARK: - The input that frees the relay

  /// The slice starts, then the user taps another gap on relay A, or the tap comes first; the tap times out at 120
  /// seconds. The timeout's input sends the slice's page that waited, and answering it delivers the result; at no point
  /// is the slice left with no request, no timer and no result.
  @Test(arguments: [false, true])
  func theInputThatEndsAnotherLoadSendsWhatWaited(_ tapFirst: Bool) throws {
    var world = Rules.busyWorld(nil)
    world.driver.relayEvents[Fix.relayA] = EndWorld.notes(0, count: 3, step: 300)
    if tapFirst { world.driver.send(.fillGap(Self.otherGap)) }
    world.driver.send(.loadOlder(try world.loader.askNext(lowest: world.lowest)))
    if !tapFirst {
      let first = try #require(Rules.firstPending(world.driver))
      world.driver.send(.fillGap(Self.otherGap))
      world.driver.answer(first)
    }
    #expect(Rules.sliceRequests(world.driver, on: Fix.relayA).isEmpty, "the slice's page waits for the tap")
    #expect(Self.notStranded(world))
    world.advance(120)
    Rules.fireDue(&world)
    #expect(!Rules.sliceRequests(world.driver, on: Fix.relayA).isEmpty, "the tap's timeout sent the slice's page")
    #expect(Self.notStranded(world))
    while let id = Rules.firstPending(world.driver) { world.driver.answer(id) }
    let ended = world.take(1)
    let result = try #require(ended)
    #expect(result.outcome == .answered(holes: false, cut: false))
  }

  /// The slice's first page is answered at 100 seconds, while a tap that started at 50 runs; the slice's own limit passes
  /// at 120 while its next page waits. The tap's timeout at 170 sends that page, with the 20 seconds the slice had left;
  /// left unanswered, the slice's limit at 190 ends it, failed by none of its waiting: its relay answered a page.
  @Test func theLimitPassingWhileTheSliceWaitsLeavesItItsTimeLeft() throws {
    var world = Rules.busyWorld(nil)
    world.driver.send(.loadOlder(try world.loader.askNext(lowest: world.lowest)))
    let first = try #require(Rules.firstPending(world.driver))
    world.advance(50)
    world.driver.send(.fillGap(Self.otherGap))
    world.advance(50)
    world.driver.answer(first)
    world.advance(70)
    Rules.fireDue(&world)
    #expect(world.driver.machine.endSlices.results[1] == nil, "the slice's own limit passed while it waited")
    let next = try #require(Rules.sliceRequests(world.driver, on: Fix.relayA).first)
    #expect(Self.notStranded(world))
    world.advance(19)
    Rules.fireDue(&world)
    #expect(world.driver.pending[next] != nil, "one second before the 20 it had left")
    world.advance(1)
    Rules.fireDue(&world)
    let ended = world.take(1)
    let result = try #require(ended)
    #expect(result.outcome == .answered(holes: true, cut: true))
  }

  /// The slice's next page waits behind a tap of another gap, and meanwhile the store confirms the slice's seconds
  /// covered: the tap's timeout ends the slice in the same input, answered by the store, with no request of its own
  /// after its first.
  @Test func aSliceCoveredWhileItWaitsEndsWithTheInputThatFreesItsRelay() throws {
    var world = Rules.busyWorld(nil)
    let request = try world.loader.askNext(lowest: world.lowest)
    let slice = request.slice(unixNow: world.driver.unix)
    world.driver.send(.loadOlder(request))
    let first = try #require(Rules.firstPending(world.driver))
    world.driver.send(.fillGap(Self.otherGap))
    world.driver.answer(first)
    let shape = Filter(authors: [Fix.authors[0].publicKey], kinds: SyncConfig().kinds).shape
    world.driver.send(
      .coverageRecorded(
        CoverageInterval(relay: Fix.relayA, shape: shape, since: slice.lowerBound, until: slice.upperBound)))
    #expect(Self.notStranded(world))
    let mark = world.driver.commands.count
    world.advance(120)
    Rules.fireDue(&world)
    let fetches = world.driver.commands[mark...].filter {
      if case .submit(Fix.relayA, let spec) = $0 { spec.mode == .fetch } else { false }
    }
    #expect(fetches.isEmpty)
    let result = try #require(world.driver.machine.endSlices.results[1])
    #expect(result.outcome == .answered(holes: false, cut: false))
  }

  // MARK: - Slots

  /// On a one-slot relay a tap that comes while the slice's page is out goes first at the slice's next page: the
  /// slice's next request goes out only after the tap's range ended. On a relay with two slots the slice's page out
  /// stays beside the tap, and nothing more of the slice joins it.
  @Test(arguments: [1, 2])
  func aTapGoesFirstAtTheSlicesNextPage(_ slots: Int) throws {
    var world = EndWorld([0: [Fix.relayA]], information: RelayInformation(maxSubscriptions: slots))
    world.driver.relayEvents[Fix.relayA] = EndWorld.notes(0, count: 20, step: 300)
    world.driver.autoAnswer = false
    world.driver.send(.loadOlder(try world.loader.askNext(lowest: world.lowest)))
    let first = try #require(Rules.firstPending(world.driver))
    world.driver.send(.fillGap(Self.otherGap))
    let tap = try #require(world.driver.pending.keys.first { $0 != first })
    #expect(!world.driver.cancelled.contains(first))
    world.driver.answer(first)
    #expect(Rules.sliceRequests(world.driver, on: Fix.relayA).isEmpty)
    #expect(world.driver.pending.keys.sorted { $0.description < $1.description } == [tap])
    Rules.answerOthers(&world)
    #expect(!Rules.sliceRequests(world.driver, on: Fix.relayA).isEmpty)
    while let id = Rules.firstPending(world.driver) { world.driver.answer(id) }
    #expect(world.take(1)?.outcome == .answered(holes: false, cut: false))
  }

  // MARK: - Shared requests and local parts

  /// A retention hold keeps a tap and a slice of the same seconds on relay A, which then share one request: it counts as
  /// sent for the slice, so its timeout fails the slice and its CLOSED backs relay A off.
  @Test(arguments: [false, true])
  func aRequestSharedWithATapCountsForTheSlice(_ closes: Bool) throws {
    var world = Rules.busyWorld(nil)
    let request = try world.loader.askNext(lowest: world.lowest)
    world.driver.send(.requestRetention)
    world.driver.send(.fillGap(GapFillRequest(request.slice(unixNow: world.driver.unix))))
    world.driver.send(.loadOlder(request))
    world.driver.send(
      .retentionFinished(undecodableShapes: [], coverage: world.driver.machine.coverage))
    let shared = try #require(Rules.firstPending(world.driver))
    #expect(world.driver.pending.count == 1)
    if closes {
      world.driver.answer(shared, ends: [.closed(RelayReason("error: down"))])
    } else {
      world.advance(121)
      Rules.fireDue(&world)
    }
    let ended = world.take(1)
    let result = try #require(ended)
    #expect(result.sent)
    if closes {
      if case .failed = result.outcome {} else { Issue.record("outcome \(result.outcome)") }
    } else {
      #expect(result.outcome == .failed(.timeLimit))
    }
    #expect(world.driver.machine.endSlices.backsOff(Fix.relayA, at: world.driver.now) == closes)
    #expect(world.loader.askedDownTo == nil)
  }

  /// Authors 0 on relay A and 1 on relay B; a retention hold keeps the slice, and when it is released relay A's part is
  /// covered, so only relay B is asked, and it times out: the slice failed, as when no relay answered, and the position
  /// stays.
  @Test func aPartCoveredAtReleaseDoesNotAnswerForTheNetwork() throws {
    var world = EndWorld([0: [Fix.relayA], 1: [Fix.relayB]], answers: false)
    let request = try world.loader.askNext(lowest: world.lowest)
    let slice = request.slice(unixNow: world.driver.unix)
    world.driver.send(.requestRetention)
    world.driver.send(.loadOlder(request))
    var snapshot = world.driver.machine.coverage
    let shape = Filter(authors: [Fix.authors[0].publicKey], kinds: SyncConfig().kinds).shape
    snapshot.record(CoverageInterval(relay: Fix.relayA, shape: shape, since: slice.lowerBound, until: slice.upperBound))
    world.driver.send(.retentionFinished(undecodableShapes: [], coverage: snapshot))
    #expect(world.driver.pending.values.allSatisfy { $0.relay == Fix.relayB })
    world.advance(121)
    Rules.fireDue(&world)
    let ended = world.take(1)
    let result = try #require(ended)
    #expect(result.outcome == .failed(.timeLimit))
    #expect(result.sent)
    #expect(world.loader.askedDownTo == nil)
  }

}

extension SyncMachineEndSliceWaitTests {
  // MARK: - Refusals

  /// Relay A closes the slice's request and the transport sends it again; 64 gap fills of covered seconds end before
  /// the request is answered: the slice's refusal is still there when it ends, and relay A backs off.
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
  /// data mode, the position stays, and B keeps what its answered page proved. A slice a retention hold kept does the
  /// same.
  @Test(arguments: [false, true])
  func mobileDataStopsTheSliceBeforeTheReplan(_ held: Bool) throws {
    var config = Fix.config
    config.budget.mobileData = 1
    let slice = (EndWorld.lowest - 3600)...EndWorld.lowest
    var world = EndWorld(
      [0: [Fix.relayA], 1: [Fix.relayB]], covered: [.init(0, Fix.relayA, slice)], config: config, answers: false)
    world.driver.relayEvents[Fix.relayB] = EndWorld.notes(1, count: 20, step: 60)
    if held { world.driver.send(.requestRetention) }
    world.driver.send(.loadOlder(try world.loader.askNext(lowest: world.lowest)))
    var proven: Int64?
    if !held {
      let first = try #require(Rules.firstPending(world.driver))
      world.driver.answer(first)
      proven = (world.driver.relayEvents[Fix.relayB] ?? []).filter { world.driver.stored.contains($0.id) }
        .map(\.createdAt).min()
    }
    world.driver.send(.mobileData(true))
    #expect(!world.driver.machine.plan.relays.contains(Fix.relayB), "the replan dropped relay B")
    if held {
      world.driver.send(.retentionFinished(undecodableShapes: [], coverage: world.driver.machine.coverage))
    }
    while let id = Rules.firstPending(world.driver) { world.driver.answer(id) }
    let ended = world.take(1)
    let result = try #require(ended)
    #expect(result.outcome == .waiting(.mobileData))
    #expect(world.loader.askedDownTo == nil)
    if let proven {
      let author = Fix.authors[1].publicKey
      let covered = world.driver.machine.coverage.covered(author, on: Fix.relayB)
      #expect(covered.contains { $0.contains(proven + 1) && $0.contains(slice.upperBound) })
    }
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

  // MARK: - The pager's pages

  /// A one-slot relay with two pages a range; the slice is one second. Its first page is answered empty, then six other
  /// gaps come one after another and the relay goes silent on each: the slice's second page goes out once, and only its empty
  /// answer claims the second; a cancelled end of it claims nothing.
  @Test(arguments: [false, true])
  func aSliceSendsNoMoreThanItsPagersPages(_ cancelledAnswer: Bool) throws {
    var config = Fix.config
    config.gapPages = 2
    var world = EndWorld([0: [Fix.relayA]], information: RelayInformation(maxSubscriptions: 1), config: config)
    world.driver.autoAnswer = false
    let second = EndWorld.lowest
    world.driver.send(.loadOlder(EndSliceRequest(through: second, span: 0)))
    let first = try #require(Rules.firstPending(world.driver))
    world.driver.answer(first)
    for _ in 0..<6 {
      world.driver.send(.fillGap(Self.otherGap))
      let slices = Rules.sliceRequests(world.driver, on: Fix.relayA)
      for id in world.driver.pending.keys.sorted(by: { $0.description < $1.description }) where !slices.contains(id) {
        world.driver.answer(id, ends: [.timedOut])
      }
    }
    let asks = world.driver.submitted(.fetch).filter { relay, spec in
      relay == Fix.relayA && spec.filters.contains { ($0.since ?? .min) <= second && ($0.until ?? .max) >= second }
    }
    #expect(asks.count <= 2, "\(asks.count) requests for the second")
    let author = Fix.authors[0].publicKey
    if let last = Rules.sliceRequests(world.driver, on: Fix.relayA).first {
      world.driver.answer(last, ends: cancelledAnswer ? [.cancelled] : nil)
    }
    while let id = Rules.firstPending(world.driver) { world.driver.answer(id) }
    let claimed = world.driver.machine.coverage.covered(author, on: Fix.relayA).contains { $0.contains(second) }
    #expect(claimed == !cancelledAnswer)
  }
}
