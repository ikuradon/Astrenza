import AstrenzaCore
import NostrKit
import RelayCore
import Testing

@testable import SyncCore

// The rules of a slice beside what else happens: the path's cost changing under it, the end's progress, other work on
// its relays and the earliest back-off.
extension SyncMachineEndSliceRuleTests {
  static func firstPending(_ driver: SyncDriver) -> RequestID? {
    driver.pending.keys.min(by: { $0.description < $1.description })
  }

  // MARK: - The path's cost

  /// A slice pages relay A when the path turns metered (or mobile data mode comes on) after its first page: one that was
  /// tapped goes on to its end and moves the position; one that was not sends nothing more, keeps what its answered
  /// page proved, waits for a tap and leaves the position.
  static func onlyATappedSliceGoesOnOnACostlyPath(_ mutant: EndSliceMutant?) -> [String] {
    var problems: [String] = []
    for mobileData in [false, true] {
      for tapped in [false, true] {
        let label = "\(mobileData ? "mobile data" : "metered"), \(tapped ? "tapped" : "not tapped")"
        problems += costTurnsMidSlice(mobileData: mobileData, tapped: tapped, mutant).map { "\(label): \($0)" }
      }
    }
    return problems
  }

  private static func costTurnsMidSlice(mobileData: Bool, tapped: Bool, _ mutant: EndSliceMutant?) -> [String] {
    var world = EndWorld([0: [Fix.relayA]], mutant: mutant)
    world.driver.relayEvents[Fix.relayA] = EndWorld.notes(0, count: 40, step: 60)
    world.driver.autoAnswer = false
    guard let request = world.loader.nextSlice(lowest: world.lowest, tapped: tapped) else { return ["no slice"] }
    world.driver.send(.loadOlder(request))
    guard let first = firstPending(world.driver) else { return ["the slice sent nothing"] }
    world.driver.answer(first)
    guard firstPending(world.driver) != nil else { return ["one page answered the slice"] }
    world.driver.send(mobileData ? .mobileData(true) : .meteredPath(true))
    let sent = world.driver.commands.count
    while let id = firstPending(world.driver) { world.driver.answer(id) }
    guard let result = world.take(1) else { return ["the slice did not end"] }
    let slice = request.slice(unixNow: world.driver.unix)
    let after = world.fetches(after: sent).count
    return tapped
      ? tappedWentOn(world, result, slice: slice, fetchesAfter: after)
      : untappedWaits(world, result, slice: slice, fetchesAfter: after, mobileData: mobileData)
  }

  private static func tappedWentOn(
    _ world: EndWorld, _ result: EndSliceResult, slice: ClosedRange<Int64>, fetchesAfter: Int
  ) -> [String] {
    var problems: [String] = []
    if fetchesAfter == 0 { problems.append("the tapped slice stopped") }
    if result.outcome != .answered(holes: false, cut: false) { problems.append("outcome \(result.outcome)") }
    if world.loader.askedDownTo != slice.lowerBound { problems.append("the tapped slice did not move the position") }
    return problems
  }

  private static func untappedWaits(
    _ world: EndWorld, _ result: EndSliceResult, slice: ClosedRange<Int64>, fetchesAfter: Int, mobileData: Bool
  ) -> [String] {
    var problems: [String] = []
    if fetchesAfter > 0 { problems.append("\(fetchesAfter) fetches after") }
    if result.outcome != .waiting(mobileData ? .mobileData : .meteredPath) { problems.append("\(result.outcome)") }
    if world.loader.askedDownTo != nil { problems.append("the stopped slice moved the position") }
    if world.loader.asksByItself(now: world.driver.now, pathAvailable: true, foreground: true) {
      problems.append("the loader asks by itself")
    }
    let kept = world.driver.machine.coverage.covered(Fix.authors[0].publicKey, on: Fix.relayA)
    if !kept.contains(where: { $0.overlaps(slice) }) {
      problems.append("the answered page's coverage was not kept: \(kept)")
    }
    return problems
  }

  // MARK: - Progress

  /// The lowest post shown is at the second 60 and the relay holds one post at the second 0: every slice ends strictly
  /// below the one before, the post is counted once, and the slice reaching the second 0 ends the loader, with no
  /// failure. A hundredth post at the lowest second itself still leaves the next slice wholly below the first.
  static func noSliceAsksASecondTwice(_ mutant: EndSliceMutant?) -> [String] {
    var problems: [String] = []
    var world = EndWorld([0: [Fix.relayA]], mutant: mutant)
    world.lowest = 60
    world.driver.relayEvents[Fix.relayA] = [Fix.authors[0].sign(createdAt: 0, kind: 1, content: "the oldest second")]
    for _ in 0..<10 { guard world.step() != nil else { break } }
    problems += strictlyDescending(world.results.map(\.slice))
    if world.loader.state != .reachedOldest { problems.append("at the second 60: \(world.loader.state)") }
    if world.results.map(\.posts).reduce(0, +) != 1 { problems.append("posts \(world.results.map(\.posts))") }
    if world.results.contains(where: { if case .failed = $0.outcome { true } else { false } }) {
      problems.append("a slice failed")
    }
    var hundredth = EndWorld([0: [Fix.relayA]], mutant: mutant)
    hundredth.driver.relayEvents[Fix.relayA] = EndWorld.notes(0, count: 4, step: 1200)
    _ = hundredth.step(hundredth: EndWorld.lowest)
    for _ in 0..<2 { _ = hundredth.step() }
    if hundredth.results.count != 3 { problems.append("\(hundredth.results.count) slices with the hundredth") }
    problems += strictlyDescending(hundredth.results.map(\.slice)).map { "the hundredth at the lowest: \($0)" }
    return problems
  }

  private static func strictlyDescending(_ slices: [ClosedRange<Int64>]) -> [String] {
    guard slices.count > 1 else { return slices.isEmpty ? ["no slice"] : [] }
    return (1..<slices.count).compactMap { index in
      slices[index].upperBound < slices[index - 1].lowerBound
        ? nil : "slice \(index) \(slices[index]) is not below \(slices[index - 1])"
    }
  }

  // MARK: - Other work

  /// The other work a slice gives way to, each started on relay A (or for every relay) in the slice's seconds or the
  /// window: a tap in the slice's seconds with a profile query of them, a pull, a tap in the window, a retention.
  typealias Work = @Sendable (inout EndWorld, ClosedRange<Int64>) -> Void

  static let otherWork: [(String, Work)] = [
    (
      "a tap and a profile",
      { world, slice in
        world.driver.send(.fillGap(GapFillRequest(slice)))
        world.driver.send(
          .query(
            .start(
              QueryID(1), QueryFixtures.spec(since: slice.lowerBound, until: slice.upperBound),
              lists: QueryFixtures.lists(), coverage: ShapeCoverage())))
      }
    ),
    (
      "a pull",
      { world, _ in
        world.advance(60)
        world.driver.send(.resume)
      }
    ),
    ("a tap in the window", { world, _ in world.driver.send(.fillGap(windowTap)) }),
    ("a retention", { world, _ in world.driver.send(.requestRetention) }),
  ]

  /// While a slice pages relay A, with one slot or two, each kind of other work starts there: in that input the slice's
  /// page out is cancelled and the other work goes out (a retention runs), so it never waits for the slice. The slice
  /// ends busy, as sent, keeps what its answered page proved, leaves the position, and asks again by itself only after
  /// the loader's pause.
  static func aSliceStopsForOtherWorkOnItsRelay(_ mutant: EndSliceMutant?) -> [String] {
    otherWork.flatMap { label, work in
      [1, 2].flatMap { slots in stopsFor(work, slots: slots, mutant).map { "\(label), \(slots) slots: \($0)" } }
    }
  }

  private static func stopsFor(
    _ work: Work, slots: Int, _ mutant: EndSliceMutant?
  ) -> [String] {
    var world = EndWorld([0: [Fix.relayA]], information: RelayInformation(maxSubscriptions: slots), mutant: mutant)
    world.driver.relayEvents[Fix.relayA] =
      EndWorld.notes(0, count: 120, step: 30) + Fix.notes(0, count: 20, newest: Fix.now - 3700, step: 120)
    world.driver.autoAnswer = false
    guard let request = world.loader.nextSlice(lowest: world.lowest) else { return ["no slice"] }
    let slice = request.slice(unixNow: world.driver.unix)
    world.driver.send(.loadOlder(request))
    guard let first = firstPending(world.driver) else { return ["the slice sent nothing"] }
    world.driver.answer(first)
    guard let second = firstPending(world.driver) else { return ["one page answered the slice"] }
    let mark = world.driver.commands.count
    work(&world, slice)
    var problems: [String] = []
    if !world.driver.cancelled.contains(second) { problems.append("the slice's page stayed out beside the work") }
    if !sliceRequests(world.driver, on: Fix.relayA).isEmpty { problems.append("a slice's request is out") }
    if !workStarted(world, after: mark) { problems.append("the work did not go out in its input") }
    guard let result = world.take(1) else { return problems + ["the slice did not end in that input"] }
    return problems + stoppedBusy(world, result, slice: slice) + asksAgainAfterThePause(world)
  }

  /// A request of the other work went out on relay A, or the retention ran, after the first `mark` commands.
  private static func workStarted(_ world: EndWorld, after mark: Int) -> Bool {
    world.driver.commands[mark...].contains { command in
      switch command {
      case .runRetention: true
      case .submit(Fix.relayA, let spec): spec.mode == .fetch
      default: false
      }
    }
  }

  /// The slice stopped busy after it sent: the position where it was, what its answered page proved kept.
  private static func stoppedBusy(_ world: EndWorld, _ result: EndSliceResult, slice: ClosedRange<Int64>) -> [String] {
    var problems: [String] = []
    if result.outcome != .waiting(.busy) { problems.append("outcome \(result.outcome)") }
    if !result.sent { problems.append("it reads as not sent") }
    if world.loader.askedDownTo != nil { problems.append("the position moved") }
    let kept = world.driver.machine.coverage.covered(Fix.authors[0].publicKey, on: Fix.relayA)
    if !kept.contains(where: { $0.overlaps(slice) }) { problems.append("the answered page's proof was not kept") }
    return problems
  }

  /// The loader asks again by itself, though not at once.
  static func asksAgainAfterThePause(_ world: EndWorld) -> [String] {
    let now = world.driver.now
    var problems: [String] = []
    if world.loader.asksByItself(now: now, pathAvailable: true, foreground: true) {
      problems.append("the loader asks again at once")
    }
    if !world.loader.asksByItself(now: now + EndLoader.busyPause, pathAvailable: true, foreground: true) {
      problems.append("the loader does not ask again after the pause")
    }
    return problems
  }

  /// Each kind of other work runs or waits on relay A (or a retention is asked for while relay A pages a tap) when a
  /// slice is asked: the slice ends busy in that input, sending nothing and cancelling nothing, and the position stays.
  static func aSliceNeverStartsBesideOtherWork(_ mutant: EndSliceMutant?) -> [String] {
    var problems: [String] = []
    for (label, work) in otherWork + [("a tap held for a retention", heldTap)] {
      var world = busyWorld(mutant)
      guard let request = world.loader.nextSlice(lowest: world.lowest) else { return ["no slice"] }
      work(&world, request.slice(unixNow: world.driver.unix))
      let mark = world.driver.commands.count
      world.driver.send(.loadOlder(request))
      let after = world.driver.commands[mark...]
      if after.contains(where: { if case .cancel = $0 { true } else { false } }) {
        problems.append("\(label): a request was cancelled")
      }
      if after.contains(where: { if case .submit(_, let spec) = $0 { spec.mode == .fetch } else { false } }) {
        problems.append("\(label): the slice sent")
      }
      guard let result = world.take(1) else {
        problems.append("\(label): the slice did not end at once")
        continue
      }
      if result.outcome != .waiting(.busy) || result.sent { problems.append("\(label): \(result.outcome)") }
      if world.loader.askedDownTo != nil { problems.append("\(label): the position moved") }
    }
    return problems
  }

  /// A tap of another gap on relay A while a retention runs: it is held until the retention finishes.
  static let heldTap: Work = { world, _ in
    world.driver.send(.requestRetention)
    world.driver.send(.fillGap(windowTap))
  }

  /// The requests out on the relay that page only for slices.
  static func sliceRequests(_ driver: SyncDriver, on relay: RelayURL) -> Set<RequestID> {
    Set(
      driver.pending.filter { id, request in
        guard request.relay == relay, case .page(let range, _)? = driver.machine.owners[id],
          let range = driver.machine.ranges[range]
        else { return false }
        return driver.machine.pagesOnlyForSlices(range)
      }.keys)
  }

  // MARK: - Back-off

  /// Relay A closes a slice and backs off for 30 seconds; 20 seconds later relay B closes the next and backs off until
  /// 50 seconds in. A tap a second later finds both in back-off: it waits for the earlier end, A's.
  static func aSliceWaitsForTheEarliestBackoff(_ mutant: EndSliceMutant?) -> [String] {
    var world = EndWorld([0: [Fix.relayA], 1: [Fix.relayB]], mutant: mutant)
    world.fail(Fix.relayA)
    guard world.step() != nil else { return ["the first slice did not end"] }
    world.heal(Fix.relayA)
    world.advance(20)
    world.fail(Fix.relayB)
    guard world.step() != nil else { return ["the second slice did not end"] }
    world.heal(Fix.relayB)
    world.advance(1)
    guard let result = world.step(tapped: true) else { return ["the tap did not end"] }
    let earliest = Instant.zero + .seconds(30)
    return result.outcome == .waitingForBackoff(until: earliest) ? [] : ["the tap: \(result.outcome)"]
  }
}
