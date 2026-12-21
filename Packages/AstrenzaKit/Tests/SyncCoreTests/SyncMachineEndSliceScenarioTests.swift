import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// The end of the home timeline's slices in scenarios (decision 0002, "End slices"): the home floor, the slices'
/// holes, the back-off's length, the span, the tap after a stop, the backfill and the pull giving way or holding a
/// slice, a one-slot relay's stream, and a restart.
struct SyncMachineEndSliceScenarioTests {
  typealias Fix = SyncFixtures

  // MARK: - The home floor

  /// Author 0's stored coverage reaches two days back, author 1's five hours, author 2 has only the window and reads
  /// relay C, which cannot serve the account: author 2 is listed, not routed, and the floor is author 1's start, the
  /// newest over the routed follows.
  @Test func theFloorIsTheNewestStartOverEveryRoutedFollow() {
    let twoDays = (Fix.now - 2 * 86_400)...(Fix.now - 2 * 86_400 + 3600)
    let fiveHours = (Fix.now - 5 * 3600)...(Fix.now - 4 * 3600)
    var world = EndWorld(
      [0: [Fix.relayA], 1: [Fix.relayB], 2: [Fix.relayC]],
      covered: [.init(0, Fix.relayA, twoDays), .init(1, Fix.relayB, fiveHours)])
    #expect(world.driver.machine.homeFloor == world.driver.machine.windowStart, "author 2 starts at the window")
    world.driver.send(.routeCannotServe(Fix.relayC, reason: "paid"))
    #expect(world.driver.machine.plan.unrouted[Fix.authors[2].publicKey] == .cannotServe)
    #expect(world.driver.machine.homeFloor == fiveHours.lowerBound)
  }

  /// No follow the plan routes: no floor, and a slice has no relay to ask; the loader waits for a tap.
  @Test func noRoutedFollowHasNoFloorAndNoRelayToAsk() throws {
    var world = EndWorld([0: [Fix.relayA]])
    world.driver.send(.routeCannotServe(Fix.relayA, reason: "paid"))
    #expect(world.driver.machine.homeFloor == nil)
    let sent = world.driver.commands.count
    let stepped1 = world.step()
    let result = try #require(stepped1)
    #expect(result.outcome == .noRelay)
    #expect(world.fetches(after: sent).isEmpty)
    #expect(world.loader.state == .noRelay)
    #expect(!world.loader.asksByItself(now: world.driver.now, pathAvailable: true, foreground: true))
    #expect(EndWorld([:]).driver.machine.homeFloor == nil, "no follows, no floor")
  }

  /// Going offline (the path down, every relay offline) unroutes nobody, so the floor stays.
  @Test func goingOfflineUnroutesNobody() {
    let deep = (Fix.now - 2 * 86_400)...(Fix.now - 2 * 86_400 + 3600)
    var world = EndWorld([0: [Fix.relayA], 1: [Fix.relayB]], covered: [.init(0, Fix.relayA, deep)])
    let floor = world.driver.machine.homeFloor
    world.driver.send(.networkPath(available: false))
    for failures in 1...6 {
      for relay in [Fix.relayA, Fix.relayB] {
        var status = SyncDriver.status(.offline)
        status.failures = failures
        world.driver.send(.relayStatus(relay, status))
      }
    }
    world.driver.send(.timer(.replan))
    #expect(world.driver.machine.plan.unrouted.isEmpty)
    #expect(world.driver.machine.listedUnreachable.isEmpty)
    #expect(floor == world.driver.machine.windowStart)
    #expect(world.driver.machine.homeFloor == floor)
  }

  // MARK: - Slices

  /// A slice whose pieces the coverage holds on every relay sends nothing and moves the position at once.
  @Test func aCoveredSliceSendsNothing() throws {
    let covered = (EndWorld.lowest - 3600)...EndWorld.lowest
    var world = EndWorld(
      [0: [Fix.relayA], 1: [Fix.relayB]], covered: [.init(0, Fix.relayA, covered), .init(1, Fix.relayB, covered)])
    let sent = world.driver.commands.count
    let stepped2 = world.step()
    let result = try #require(stepped2)
    #expect(world.fetches(after: sent).isEmpty)
    #expect(!result.sent)
    #expect(result.outcome == .answered(holes: false, cut: false))
    #expect(result.askedDownTo == covered.lowerBound)
    #expect(world.loader.askedDownTo == covered.lowerBound)
  }

  /// Relay B fails every slice (closing them, then backing off): author 1's holes in three adjacent slices are one
  /// gap row, from the oldest slice's lower end to the first slice's upper end.
  @Test func holesOfAFailingRelayInAdjacentSlicesAreOneRow() throws {
    var world = EndWorld([0: [Fix.relayA], 1: [Fix.relayB]])
    world.fail(Fix.relayB)
    for _ in 0..<3 {
      let stepped3 = world.step()
      try #require(stepped3 != nil)
      world.advance(10)
    }
    let first = try #require(world.results.first?.slice)
    let last = try #require(world.results.last?.slice)
    #expect(world.rows == [last.lowerBound...first.upperBound])
    #expect(world.missing(0).isEmpty)
    #expect(world.results.allSatisfy { $0.outcome == .answered(holes: true, cut: false) })
  }

  /// The relay rate-limits a slice's request and the transport sends it again after the relay's ten minutes: the
  /// slice completes, and the relay is left out of the end's slices for those ten minutes, longer than the first
  /// back-off.
  @Test func aRateLimitedRelayIsLeftAloneForItsOwnDelay() throws {
    var world = EndWorld([0: [Fix.relayA], 1: [Fix.relayB]])
    world.driver.autoAnswer = false
    world.driver.send(.loadOlder(try world.loader.askNext(lowest: world.lowest)))
    let request = try #require(world.driver.pending.first { $0.value.relay == Fix.relayB }?.key)
    world.driver.send(
      .rateLimited(Fix.relayB, request, RateLimit(relayDelay: .minutes(10), wait: .minutes(10))))
    world.driver.autoAnswer = true
    for id in world.driver.pending.keys.sorted(by: { $0.description < $1.description }) { world.driver.answer(id) }
    let stepped4 = world.take(1)
    let result = try #require(stepped4)
    #expect(result.outcome == .answered(holes: false, cut: false))
    #expect(world.driver.machine.endSlices.backoffs[Fix.relayB]?.until == world.driver.now + .minutes(10))
    world.advance(9 * 60)
    let sent = world.driver.commands.count
    let stepped5 = world.step()
    try #require(stepped5 != nil)
    #expect(world.fetches(to: Fix.relayB, after: sent).isEmpty)
    world.advance(61)
    let later = world.driver.commands.count
    let stepped6 = world.step()
    try #require(stepped6 != nil)
    #expect(!world.fetches(to: Fix.relayB, after: later).isEmpty)
    #expect(world.driver.machine.endSlices.backoffs[Fix.relayB] == nil, "an answer ends the back-offs in a row")
  }

  /// The back-off doubles per strike in a row up to fifteen minutes, and a relay's longer delay wins.
  @Test func theBackoffDoublesUpToFifteenMinutes() {
    let waits = (1...7).map { EndBackoff.wait(strikes: $0, relayDelay: nil) }
    #expect(waits.map(\.milliseconds) == [30, 60, 120, 240, 480, 900, 900].map { $0 * 1000 })
    #expect(EndBackoff.wait(strikes: 1, relayDelay: .minutes(20)) == .minutes(20))
    #expect(EndBackoff.wait(strikes: 3, relayDelay: .seconds(5)) == .seconds(120))
  }

  /// A slice that has to send, asked while a pull's resume runs, ends busy at once and sends nothing: never beside it.
  /// Asked again once the resume ended and the loader's pause passed, it goes out and is answered.
  @Test func noSliceStartsWhileAPullRuns() throws {
    var world = EndWorld([0: [Fix.relayA]])
    world.driver.autoAnswer = false
    world.advance(600)
    world.driver.send(.resume)
    #expect(world.driver.machine.isResuming)
    let resumePages = Set(world.driver.pending.keys)
    #expect(!resumePages.isEmpty)
    world.driver.send(.loadOlder(try world.loader.askNext(lowest: world.lowest)))
    #expect(Set(world.driver.pending.keys) == resumePages, "no slice beside the resume")
    let busy = world.take(1)
    #expect(busy?.outcome == .waiting(.busy))
    #expect(busy?.sent == false)
    while let id = world.driver.pending.keys.min(by: { $0.description < $1.description }) { world.driver.answer(id) }
    #expect(!world.driver.machine.isResuming)
    world.advance(Int64(EndLoader.busyPause.milliseconds / 1000))
    #expect(world.loader.asksByItself(now: world.driver.now, pathAvailable: true, foreground: true))
    world.driver.autoAnswer = true
    #expect(world.step()?.outcome == .answered(holes: false, cut: false))
  }

  /// The backfill pages a gap row of the absence when a slice is asked: it stops (its page cancelled) and loads its
  /// range again after the slice. Never two requests on the relay at once.
  @Test func theBackfillGivesWayToASlice() throws {
    // Author 0's stored coverage ends eight hours ago: the hours since are a gap row the backfill loads.
    var world = EndWorld(
      [0: [Fix.relayA]], covered: [.init(0, Fix.relayA, (Fix.now - 10 * 3600)...(Fix.now - 8 * 3600))],
      backfill: true, answers: false)
    world.driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 160, newest: Fix.now - 10, step: 180)
    #expect(world.driver.machine.isBackfilling)
    let backfillPages = Set(world.driver.pending.keys)
    #expect(!backfillPages.isEmpty)
    world.lowest = Fix.now - 10 * 3600
    world.driver.send(.loadOlder(try world.loader.askNext(lowest: world.lowest)))
    #expect(!world.driver.machine.isBackfilling)
    #expect(backfillPages.isSubset(of: Set(world.driver.cancelled)), "its pages are cancelled")
    var most = 0
    var backfilledAgain = false
    while let id = world.driver.pending.keys.min(by: { $0.description < $1.description }) {
      most = max(most, world.driver.pending.values.filter { $0.relay == Fix.relayA }.count)
      backfilledAgain = backfilledAgain || world.driver.machine.isBackfilling
      world.driver.answer(id)
    }
    #expect(most <= 1)
    #expect(world.take(1) != nil)
    #expect(backfilledAgain, "the backfill loaded its range again after the slice")
  }

  /// Relay A allows one subscription: its live stream yields to the slice's first piece and goes out again once, after
  /// the third, never between two pieces; with the queue's waiting pieces not counted, it would bounce.
  @Test(arguments: [nil, GapFillMutant.queueBouncesStream])
  func aOneSlotRelaysStreamOutlivesThreeQueuedPieces(_ mutant: GapFillMutant?) throws {
    let slice = (EndWorld.lowest - 3600)...EndWorld.lowest
    var world = EndWorld(
      [0: [Fix.relayA], 1: [Fix.relayA], 2: [Fix.relayA]],
      covered: [
        .init(1, Fix.relayA, (slice.upperBound - 1800)...slice.upperBound),
        .init(2, Fix.relayA, (slice.upperBound - 900)...slice.upperBound),
      ],
      information: RelayInformation(maxSubscriptions: 1), fillMutant: mutant)
    world.driver.autoAnswer = false
    let live = try #require(world.driver.machine.relays[Fix.relayA]?.live)
    let sent = world.driver.commands.count
    world.driver.send(.loadOlder(try world.loader.askNext(lowest: world.lowest)))
    var pieces: Set<Int> = []
    while let id = world.driver.pending.keys.min(by: { $0.description < $1.description }) {
      pieces.formUnion(world.driver.machine.ranges.keys)
      world.driver.answer(id)
    }
    let after = world.driver.commands[sent...]
    let cancels = after.filter { command in
      guard case .cancel(Fix.relayA, let id) = command else { return false }
      return id == live || id.description.contains("live")
    }
    let submits = after.filter { if case .submit(Fix.relayA, let spec) = $0 { spec.mode == .stream } else { false } }
    #expect(world.take(1) != nil)
    #expect(pieces.count == 3)
    if mutant == nil {
      #expect(cancels.count == 1)
      #expect(submits.count == 1)
      #expect(world.driver.machine.relays[Fix.relayA]?.live != nil)
    } else {
      #expect(submits.count > 1, "the queue's mutant bounces the stream")
    }
  }

  /// Relay B fails the first run's slice: author 1's hole stays in coverage. A restarted machine (from what the first
  /// stored) asked for the same seconds asks relay B for author 1 again, and only for it.
  @Test func aRestartAsksAFailedRelaysHoleAgain() throws {
    var first = EndWorld([0: [Fix.relayA], 1: [Fix.relayB]])
    first.fail(Fix.relayB)
    let stepped7 = first.step()?.slice
    let slice = try #require(stepped7)
    var second = EndWorld([0: [Fix.relayA], 1: [Fix.relayB]])
    second.driver = SyncDriver(config: first.driver.machine.config)
    for relay in [Fix.relayA, Fix.relayB] { second.driver.send(.relayStatus(relay, SyncDriver.status(.open))) }
    second.driver.send(.meteredPath(false))
    second.driver.send(.start(Fix.setup([0: [Fix.relayA], 1: [Fix.relayB]], coverage: first.driver.machine.coverage)))
    let sent = second.driver.commands.count
    let stepped8 = second.step()
    let result = try #require(stepped8)
    #expect(result.slice == slice)
    #expect(second.fetches(to: Fix.relayA, after: sent).isEmpty, "author 0's part is covered")
    let asked = second.fetches(to: Fix.relayB, after: sent)
    #expect(!asked.isEmpty)
    #expect(asked.allSatisfy { $0.authors == [Fix.authors[1].publicKey] })
  }

  /// The first slice takes the second of the lowest post shown, and a slice ends at the hundredth stored post below it
  /// when that is within the span. The post sharing the lowest second is asked again, and not counted: it is shown.
  @Test func theFirstSliceIncludesTheLowestSecondAndStopsAtTheHundredthPost() throws {
    var world = EndWorld([0: [Fix.relayA]])
    let lowestPost = EndWorld.notes(0, count: 1, newest: EndWorld.lowest, step: 1)
    world.driver.relayEvents[Fix.relayA] = lowestPost
    let stepped9 = world.step(hundredth: EndWorld.lowest - 600)
    let result = try #require(stepped9)
    #expect(result.slice == (EndWorld.lowest - 600)...EndWorld.lowest)
    #expect(world.requests.first?.through == EndWorld.lowest)
    #expect(world.driver.stored.contains(lowestPost[0].id), "the post sharing the lowest second is asked again")
    #expect(result.posts == 0, "a post at or above the lowest post shown does not count")
  }
}

/// The end loader's own rules (decision 0002, "End slices"): the span, the empty run and the tap after a stop.
struct EndLoaderTests {
  static func answered(_ slice: ClosedRange<Int64>, holes: Bool = false, cut: Bool = false) -> EndSliceResult {
    EndSliceResult(slice: slice, outcome: .answered(holes: holes, cut: cut), askedDownTo: slice.lowerBound, sent: true)
  }

  /// The span doubles after a slice with fewer than fifty posts, up to a day, and halves after a cut one, down to an
  /// hour.
  @Test func theSpanDoublesWhenFewPostsAndHalvesWhenCut() throws {
    var loader = EndLoader()
    var spans: [Int64] = []
    for posts in [3, 3, 3, 3, 3, 3] {
      let request = try loader.askNext(lowest: 1_000_000)
      loader.ended(Self.answered(request.slice(unixNow: .max)), posts: posts)
      spans.append(loader.span)
    }
    #expect(spans == [7200, 14_400, 28_800, 57_600, 86_400, 86_400])
    let request = try loader.askNext(lowest: 1_000_000)
    loader.ended(Self.answered(request.slice(unixNow: .max), cut: true), posts: 80)
    #expect(loader.span == 43_200)
    let many = try loader.askNext(lowest: 1_000_000)
    loader.ended(Self.answered(many.slice(unixNow: .max)), posts: 80)
    #expect(loader.span == 43_200, "a full slice keeps the span")
    for _ in 0..<6 {
      let next = try loader.askNext(lowest: 1_000_000)
      loader.ended(Self.answered(next.slice(unixNow: .max), cut: true), posts: 80)
    }
    #expect(loader.span == 3600)
  }

  /// A day of empty slices stops the loader, with the holes of the run. A tap asks the next slice: an empty one stops it
  /// again; one with a post ends the run and the loader goes on by itself.
  @Test func aTapAfterTheStopAsksTheNextSlice() throws {
    var loader = EndLoader()
    while case .idle = loader.state {
      let request = try loader.askNext(lowest: 1_000_000)
      loader.ended(Self.answered(request.slice(unixNow: .max), holes: loader.emptyRun == 0), posts: 0)
    }
    #expect(loader.state == .stopped(emptyBack: loader.askedDownTo ?? 0, holes: true))
    #expect(!loader.asksByItself(now: .zero, pathAvailable: true, foreground: true))
    var request = try loader.askNext(lowest: 1_000_000, tapped: true)
    #expect(request.tapped)
    loader.ended(Self.answered(request.slice(unixNow: .max)), posts: 0)
    guard case .stopped = loader.state else {
      Issue.record("an empty slice after the tap goes on: \(loader.state)")
      return
    }
    request = try loader.askNext(lowest: 1_000_000, tapped: true)
    loader.ended(Self.answered(request.slice(unixNow: .max)), posts: 2)
    #expect(loader.state == .idle)
    #expect(loader.emptyRun == 0)
    #expect(!loader.runHadHole)
    #expect(loader.asksByItself(now: .zero, pathAvailable: true, foreground: true))
  }

  /// A failed slice, one that waits and one with no relay leave the position and the run; the stop of a sync moves
  /// nothing either.
  @Test func onlyAnAskedSliceMovesThePosition() throws {
    var loader = EndLoader()
    let first = try loader.askNext(lowest: 1_000_000)
    loader.ended(Self.answered(first.slice(unixNow: .max)), posts: 0)
    let position = loader.askedDownTo
    let run = loader.emptyRun
    let outcomes: [EndSliceOutcome] = [
      .failed(.stalled(.silent)), .waitingForBackoff(until: .zero), .waiting(.offline), .waiting(.meteredPath),
      .noRelay, .syncStopped,
    ]
    for outcome in outcomes {
      let request = try loader.askNext(lowest: 1_000_000)
      #expect(request.through == position.map { $0 - 1 })
      loader.ended(EndSliceResult(slice: request.slice(unixNow: .max), outcome: outcome), posts: 0)
      #expect(loader.askedDownTo == position)
      #expect(loader.emptyRun == run)
    }
  }
}
