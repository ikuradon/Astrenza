import AstrenzaCore
import NostrKit
import RelayCore
import Testing

@testable import SyncCore

/// A slice of the end beside the sync's other work (decision 0002, "End slices"): the backfill and the resume it stops,
/// a one-slot relay's stream, a slice that sends nothing, coverage writes that fail, results nobody took yet, a relay's
/// numbers, CLOSED the transport answers, and the foreground.
struct SyncMachineEndSliceLoadTests {
  typealias Fix = SyncFixtures

  static func firstPending(_ driver: SyncDriver) -> RequestID? {
    driver.pending.keys.min(by: { $0.description < $1.description })
  }

  static func onA(_ driver: SyncDriver) -> Int {
    driver.pending.values.filter { $0.relay == Fix.relayA }.count
  }

  // MARK: - The backfill, the resume and the stream

  /// The backfill pages a one-slot relay; five seconds later a slice stops it. The stream the backfill's end would
  /// send, and the resume it would start, never go out beside the slice: one request on the relay at a time, to the end.
  @Test func aSliceStartingAsTheBackfillStopsStartsNoResumeBesideIt() throws {
    var world = EndWorld(
      [0: [Fix.relayA]], covered: [.init(0, Fix.relayA, (Fix.now - 10 * 3600)...(Fix.now - 8 * 3600))],
      information: RelayInformation(maxSubscriptions: 1), backfill: true, answers: false)
    world.driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 160, newest: Fix.now - 10, step: 180)
    #expect(world.driver.machine.isBackfilling)
    world.advance(5)
    world.lowest = Fix.now - 10 * 3600
    world.driver.send(.loadOlder(try world.loader.askNext(lowest: world.lowest)))
    #expect(!world.driver.machine.isResuming)
    var most = Self.onA(world.driver)
    while let id = Self.firstPending(world.driver) {
      world.driver.answer(id)
      most = max(most, Self.onA(world.driver))
    }
    #expect(most <= 1, "\(most) requests on the one-slot relay at once")
    #expect(world.take(1) != nil)
  }

  /// Two slices asked at once of a one-slot relay: the stream gives the slot to the first slice once and goes out again
  /// once, after the second; it is never sent between them only to be cancelled.
  @Test func twoQueuedSlicesOnAOneSlotRelaySendTheStreamOnce() throws {
    var world = EndWorld([0: [Fix.relayA]], information: RelayInformation(maxSubscriptions: 1))
    world.driver.autoAnswer = false
    let live = try #require(world.driver.machine.relays[Fix.relayA]?.live)
    let first = try world.loader.askNext(lowest: world.lowest)
    let sent = world.driver.commands.count
    world.driver.send(.loadOlder(first))
    world.driver.send(.loadOlder(EndSliceRequest(through: first.through - first.span - 1, span: 3600)))
    while let id = Self.firstPending(world.driver) { world.driver.answer(id) }
    let after = world.driver.commands[sent...]
    let streams = after.filter { if case .submit(Fix.relayA, let spec) = $0 { spec.mode == .stream } else { false } }
    let cancels = after.filter { if case .cancel(Fix.relayA, let id) = $0 { id == live } else { false } }
    #expect(streams.count == 1, "the stream went out \(streams.count) times")
    #expect(cancels.count == 1, "the stream was cancelled \(cancels.count) times")
    #expect(world.driver.machine.endSlices.results.count == 2)
  }

  // MARK: - A slice that sends nothing

  /// The only relay has an AUTH question open: the slice sends nothing and fails nothing; it waits for a tap, and the
  /// position stays.
  @Test func aSliceWhoseRelayCannotServeItWaits() throws {
    var world = EndWorld([0: [Fix.relayA]])
    world.driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open, authQuestionOpen: true)))
    let sent = world.driver.commands.count
    let ended1 = world.step()
    let result = try #require(ended1)
    #expect(result.outcome == .waiting(.relaysCannotServe))
    #expect(!result.sent)
    #expect(world.fetches(after: sent).isEmpty)
    #expect(world.loader.askedDownTo == nil)
    #expect(!world.loader.asksByItself(now: world.driver.now, pathAvailable: true, foreground: true))
  }

  /// A slice asked while a retention runs ends busy, sending nothing; the coverage the retention leaves covers its
  /// seconds, so the same slice asked after the loader's pause is answered by the store, sending nothing, and moves the
  /// position.
  @Test func aSliceCoveredWhenTheRetentionEndsIsAnsweredWhenAskedAgain() throws {
    let covered = (EndWorld.lowest - 3600)...EndWorld.lowest
    var world = EndWorld([0: [Fix.relayA]])
    world.driver.send(.requestRetention)
    world.driver.send(.loadOlder(try world.loader.askNext(lowest: world.lowest)))
    let busy = world.take(1)
    #expect(busy?.outcome == .waiting(.busy))
    var snapshot = world.driver.machine.coverage
    let shape = Filter(authors: [Fix.authors[0].publicKey], kinds: SyncConfig().kinds).shape
    snapshot.record(
      CoverageInterval(relay: Fix.relayA, shape: shape, since: covered.lowerBound, until: covered.upperBound))
    world.driver.send(.retentionFinished(undecodableShapes: [], coverage: snapshot))
    world.advance(Int64(EndLoader.busyPause.milliseconds / 1000))
    #expect(world.loader.asksByItself(now: world.driver.now, pathAvailable: true, foreground: true))
    let sent = world.driver.commands.count
    let ended = world.step()
    let result = try #require(ended)
    #expect(result.outcome == .answered(holes: false, cut: false))
    #expect(!result.sent)
    #expect(world.fetches(after: sent).isEmpty)
    #expect(world.loader.askedDownTo == covered.lowerBound)
  }

  /// Author 1's only relay is down and the author listed unreachable; relay A answers author 0: the slice is asked, with
  /// no hole, and says an unreachable author is missing in it, so it is no proof that it holds every post.
  @Test func aSliceMissingOnlyAnUnreachableAuthorSaysSo() throws {
    var world = EndWorld([0: [Fix.relayA], 1: [Fix.relayB]])
    for failures in 1...4 {
      var status = SyncDriver.status(.waiting)
      status.failures = failures
      world.driver.send(.relayStatus(Fix.relayB, status))
    }
    world.driver.send(.timer(.replan))
    #expect(world.driver.machine.plan.unrouted[Fix.authors[1].publicKey] == .unreachable)
    let ended3 = world.step()
    let result = try #require(ended3)
    #expect(result.outcome == .answered(holes: false, cut: false, unreachable: true))
    #expect(world.loader.runHadHole, "the empty run says not every relay answered")
  }

  // MARK: - Coverage writes and results

  /// The store fails every coverage write: the relay answered, but nothing it proved is confirmed, so the slice keeps
  /// its holes once its writes settled.
  @Test func aFailedCoverageWriteLeavesTheSliceItsHoles() throws {
    var world = EndWorld([0: [Fix.relayA]])
    world.driver.failsCoverage = { _ in true }
    let ended4 = world.step()
    let result = try #require(ended4)
    #expect(result.outcome == .answered(holes: true, cut: false))
    #expect(!world.rows.isEmpty, "the slice is a gap row")
  }

  /// Sixty-five slices asked while the first runs, then the app goes to the background: every one ends, and every result
  /// is kept until it is taken, the first one included.
  @Test func aResultWaitsForItsCallerHoweverManySlicesEnd() {
    var world = EndWorld([0: [Fix.relayA]])
    world.driver.autoAnswer = false
    for index in 0..<65 {
      let through = EndWorld.lowest - Int64(index) * 3601
      world.driver.send(.loadOlder(EndSliceRequest(through: through, span: 3600, tapped: true)))
    }
    world.driver.send(.background)
    let results = world.driver.machine.endSlices.results
    #expect(results.count == 65)
    #expect(results[1]?.outcome == .waiting(.background))
    world.driver.send(.endSliceTaken(1))
    #expect(world.driver.machine.endSlices.results[1] == nil)
    #expect(world.driver.machine.endSlices.results.count == 64)
  }

  // MARK: - A relay's numbers

  /// A relay rate-limits a slice's request with the largest delay there is: the back-off is bounded, an hour, and still
  /// runs a second later; no addition wraps.
  @Test func aRelaysHugeDelayNeverWrapsTheBackoff() throws {
    var world = EndWorld([0: [Fix.relayA]])
    world.driver.autoAnswer = false
    world.advance(1)
    world.driver.send(.loadOlder(try world.loader.askNext(lowest: world.lowest)))
    let id = try #require(Self.firstPending(world.driver))
    world.driver.send(.rateLimited(Fix.relayA, id, RateLimit(relayDelay: .milliseconds(.max), wait: .seconds(1))))
    while let next = Self.firstPending(world.driver) { world.driver.answer(next) }
    let backoff = try #require(world.driver.machine.endSlices.backoffs[Fix.relayA])
    #expect(backoff.until == world.driver.now + EndBackoff.longestRelayDelay)
    #expect(world.driver.machine.endSlices.backsOff(Fix.relayA, at: world.driver.now + .seconds(1)))
  }

  /// The back-off's end saturates at the clock's end, the relay's delay is bounded before it is added, and the first
  /// wait holds whatever strikes or delay.
  @Test func theBackoffsNumbersSaturate() {
    let end = Instant(milliseconds: .max - 5)
    #expect(EndBackoff(strikes: 1, relayDelay: nil, now: end).until == Instant(milliseconds: .max))
    #expect(EndBackoff.wait(strikes: 1, relayDelay: .milliseconds(.max)) == EndBackoff.longestRelayDelay)
    #expect(EndBackoff.wait(strikes: 1, relayDelay: .milliseconds(.min)) == EndBackoff.first)
    #expect(EndBackoff.wait(strikes: .max, relayDelay: nil) == EndBackoff.longest)
    #expect(EndBackoff.wait(strikes: .min, relayDelay: nil) == EndBackoff.first)
  }

  // MARK: - CLOSED

  /// Relay A closes a chunk of the slice's request and the transport sends it again, answered: the slice is answered,
  /// and relay A backs off all the same.
  @Test func aClosedRequestTheTransportSendsAgainStillBacksOff() throws {
    var world = EndWorld([0: [Fix.relayA]])
    world.driver.autoAnswer = false
    world.driver.send(.loadOlder(try world.loader.askNext(lowest: world.lowest)))
    let id = try #require(Self.firstPending(world.driver))
    world.driver.send(.requestClosed(Fix.relayA, id, RelayReason("error: too many subscriptions")))
    while let next = Self.firstPending(world.driver) { world.driver.answer(next) }
    let ended5 = world.take(1)
    let result = try #require(ended5)
    #expect(result.outcome == .answered(holes: false, cut: false))
    #expect(world.driver.machine.endSlices.backsOff(Fix.relayA, at: world.driver.now))
  }

  /// Relay A's AUTH question opens while the slice's request is out, with no CLOSED for it: the slice stops there without
  /// failing (it waits for a tap, as a slice whose relays cannot serve it), and the relay does not back off.
  @Test func anAuthQuestionAloneDoesNotBackOff() throws {
    var world = EndWorld([0: [Fix.relayA]])
    world.driver.autoAnswer = false
    world.driver.send(.loadOlder(try world.loader.askNext(lowest: world.lowest)))
    world.driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open, authQuestionOpen: true)))
    while let next = Self.firstPending(world.driver) { world.driver.answer(next) }
    let ended6 = world.take(1)
    let result = try #require(ended6)
    #expect(result.outcome == .waiting(.relaysCannotServe))
    #expect(result.askedDownTo == nil)
    #expect(!world.driver.machine.endSlices.backsOff(Fix.relayA, at: world.driver.now))
  }

  /// Relay A closes the slice's request `auth-required` for good (the replay after AUTH was refused again): the slice
  /// failed, and the relay backs off.
  @Test func aTerminalAuthRequiredCloseBacksOff() throws {
    var world = EndWorld([0: [Fix.relayA]])
    world.driver.autoAnswer = false
    world.driver.send(.loadOlder(try world.loader.askNext(lowest: world.lowest)))
    let id = try #require(Self.firstPending(world.driver))
    world.driver.answer(id, ends: [.closed(RelayReason("auth-required: sign in"))])
    let ended7 = world.take(1)
    let result = try #require(ended7)
    #expect(result.outcome == .failed(.stalled(.auth)))
    #expect(world.driver.machine.endSlices.backsOff(Fix.relayA, at: world.driver.now))
  }

  // MARK: - The foreground

  /// In the background a slice that has to send waits and sends nothing; the loader asks by itself once the app is back.
  /// A slice the background stops mid-way waits the same and leaves the position; back in the foreground it is answered.
  @Test func aSliceWaitsForTheForegroundAtItsStartAndMidSlice() throws {
    var world = EndWorld([0: [Fix.relayA]])
    world.driver.send(.background)
    var sent = world.driver.commands.count
    let ended8 = world.step()
    let waiting = try #require(ended8)
    #expect(waiting.outcome == .waiting(.background))
    #expect(world.fetches(after: sent).isEmpty)
    #expect(!world.loader.asksByItself(now: world.driver.now, pathAvailable: true, foreground: false))
    #expect(world.loader.asksByItself(now: world.driver.now, pathAvailable: true, foreground: true))
    world.driver.send(.foreground)
    world.driver.autoAnswer = false
    let request = try world.loader.askNext(lowest: world.lowest)
    world.driver.send(.loadOlder(request))
    #expect(Self.firstPending(world.driver) != nil)
    world.driver.send(.background)
    let ended9 = world.take(2)
    let stopped = try #require(ended9)
    #expect(stopped.outcome == .waiting(.background))
    #expect(world.loader.askedDownTo == nil)
    world.driver.send(.foreground)
    world.driver.autoAnswer = true
    sent = world.driver.commands.count
    let ended10 = world.step()
    let answered = try #require(ended10)
    #expect(answered.outcome == .answered(holes: false, cut: false))
    #expect(answered.slice == request.slice(unixNow: world.driver.unix))
    #expect(!world.fetches(after: sent).isEmpty)
  }
}

/// The end loader's numbers: whatever a post's second, a hundredth post or a slice says, nothing traps, and the oldest
/// second ends the loader.
struct EndLoaderNumberTests {
  @Test(arguments: [Int64.min, -1, 0, 1, Int64.max])
  func extremeSecondsNeverTrap(_ second: Int64) {
    var loader = EndLoader()
    for hundredth in [nil, Int64.min, second, Int64.max] {
      guard let request = loader.nextSlice(lowest: second, hundredth: hundredth) else { continue }
      for now in [Int64.min, 0, second, Int64.max] {
        let slice = request.slice(unixNow: now)
        #expect(slice.lowerBound >= EndSliceRequest.oldest)
        #expect(EndSliceRequest.seconds(in: slice) >= 1)
      }
    }
    for through in [Int64.min, Int64.max] {
      for span in [Int64.min, 0, Int64.max] {
        _ = EndSliceRequest(through: through, span: span).slice(unixNow: .max)
      }
    }
    let whole = EndSliceResult(
      slice: Int64.min...Int64.max, outcome: .answered(holes: false, cut: false), askedDownTo: Int64.min)
    loader.ended(whole, posts: 0)
    loader.ended(whole, posts: 0)
    #expect(loader.emptyRun == .max)
    #expect(loader.state == .reachedOldest)
  }

  /// A slice whose lower end is the oldest second ends the loader there: no next slice, no failure, no asking by itself.
  @Test func theOldestSecondEndsTheLoader() throws {
    var loader = EndLoader()
    let request = try loader.askNext(lowest: 60)
    let slice = request.slice(unixNow: .max)
    #expect(slice == 0...60)
    loader.ended(EndSliceResult(slice: slice, outcome: .answered(holes: false, cut: false), askedDownTo: 0), posts: 1)
    #expect(loader.state == .reachedOldest)
    #expect(loader.nextSlice(lowest: 60) == nil)
    #expect(!loader.asksByItself(now: .zero, pathAvailable: true, foreground: true))
  }

  /// A post dated in the future: the slice ends at now and keeps its lower end.
  @Test func aFuturePostsSliceEndsAtNow() {
    let request = EndSliceRequest(through: 10_000, span: 3600)
    #expect(request.slice(unixNow: 8_000) == 6_400...8_000)
  }
}
