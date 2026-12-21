import AstrenzaCore
import NostrKit
import RelayCore
import Testing

@testable import SyncCore

// The rules of a slice beside what else happens: the path's cost changing under it, the end's progress, the other
// loads on its relays and the earliest back-off.
extension SyncMachineEndSliceRuleTests {
  static func firstPending(_ driver: SyncDriver) -> RequestID? {
    driver.pending.keys.min(by: { $0.description < $1.description })
  }

  // MARK: - The path's cost

  /// A slice pages relay A when the path turns metered (or mobile data mode comes on) after its first page: one that was
  /// tapped goes on to its end and moves the position; one that was not sends nothing more, keeps what its answered
  /// page proved, waits for a tap and leaves the position. A slice whose pieces a retention hold kept back when the path
  /// turned costly does the same once the hold is released.
  static func onlyATappedSliceGoesOnOnACostlyPath(_ mutant: EndSliceMutant?) -> [String] {
    var problems: [String] = []
    for mobileData in [false, true] {
      for tapped in [false, true] {
        let label = "\(mobileData ? "mobile data" : "metered"), \(tapped ? "tapped" : "not tapped")"
        problems += costTurnsMidSlice(mobileData: mobileData, tapped: tapped, mutant).map { "\(label): \($0)" }
        problems += costTurnsInARetentionHold(mobileData: mobileData, tapped: tapped, mutant).map {
          "\(label), retention: \($0)"
        }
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

  private static func costTurnsInARetentionHold(mobileData: Bool, tapped: Bool, _ mutant: EndSliceMutant?) -> [String] {
    var world = EndWorld([0: [Fix.relayA]], mutant: mutant)
    world.driver.send(.requestRetention)
    guard let request = world.loader.nextSlice(lowest: world.lowest, tapped: tapped) else { return ["no slice"] }
    let sentBefore = world.driver.commands.count
    world.driver.send(.loadOlder(request))
    if !world.fetches(after: sentBefore).isEmpty { return ["the slice did not wait for the retention"] }
    world.driver.send(mobileData ? .mobileData(true) : .meteredPath(true))
    let sent = world.driver.commands.count
    world.driver.send(.retentionFinished(undecodableShapes: [], coverage: world.driver.machine.coverage))
    guard let result = world.take(1) else { return ["the slice did not end"] }
    let fetched = !world.fetches(after: sent).isEmpty
    if fetched != tapped { return ["fetched after the release: \(fetched), \(result.outcome)"] }
    return []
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

  // MARK: - Other loads

  /// While a slice pages relay A, the user taps a gap in the same seconds and a profile query reads them, or the user
  /// pulls: the slice's page already out stays (never cancelled), its next page waits until the other load ended there
  /// and is never sent beside it, and the slice still ends answered, by the input that freed the relay.
  static func aSliceWaitsForEveryOtherLoadOnItsRelay(_ mutant: EndSliceMutant?) -> [String] {
    var problems: [String] = []
    let loads: [(String, (inout EndWorld, ClosedRange<Int64>) -> Void)] = [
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
    ]
    for (label, load) in loads {
      for slots in [1, 2] {
        problems += waitBehind(load, slots: slots, mutant).map { "\(label), \(slots) slots: \($0)" }
      }
    }
    return problems
  }

  /// A slice pages relay A when the user taps a gap in the window above it, on the same relay: the slice's next page
  /// waits for the tap's pages too.
  static func aSliceWaitsForATapInTheWindow(_ mutant: EndSliceMutant?) -> [String] {
    let tap: (inout EndWorld, ClosedRange<Int64>) -> Void = { world, _ in
      world.driver.send(.fillGap(GapFillRequest((Fix.now - 7200)...(Fix.now - 3601))))
    }
    return [1, 2].flatMap { slots in waitBehind(tap, slots: slots, mutant).map { "\(slots) slots: \($0)" } }
  }

  /// The slice's first page goes out, `load` comes, the slice's page is answered first and then every other request in
  /// order: a new request of the slice never goes out while another load's request is out on the relay or a resume
  /// waits for it.
  static func waitBehind(
    _ load: (inout EndWorld, ClosedRange<Int64>) -> Void, slots: Int, _ mutant: EndSliceMutant?
  ) -> [String] {
    var world = EndWorld([0: [Fix.relayA]], information: RelayInformation(maxSubscriptions: slots), mutant: mutant)
    world.driver.relayEvents[Fix.relayA] =
      EndWorld.notes(0, count: 20, step: 300) + Fix.notes(0, count: 20, newest: Fix.now - 3700, step: 120)
    world.driver.autoAnswer = false
    guard let request = world.loader.nextSlice(lowest: world.lowest) else { return ["no slice"] }
    world.driver.send(.loadOlder(request))
    guard let sliceRequest = firstPending(world.driver) else { return ["the slice sent nothing"] }
    load(&world, request.slice(unixNow: world.driver.unix))
    var problems: [String] = []
    var seen = sliceRequests(world.driver, on: Fix.relayA)
    var beside = 0
    var next: RequestID? = sliceRequest
    while let id = next ?? firstPending(world.driver) {
      next = nil
      world.driver.answer(id)
      let now = sliceRequests(world.driver, on: Fix.relayA)
      if !now.subtracting(seen).isEmpty, otherLoadOut(world.driver, on: Fix.relayA) { beside += 1 }
      seen.formUnion(now)
    }
    if world.driver.cancelled.contains(sliceRequest) { problems.append("the slice's page out was cancelled") }
    if beside > 0 { problems.append("a slice's request sent beside another load \(beside) times") }
    guard let result = world.take(1) else { return problems + ["the slice did not end"] }
    if case .answered = result.outcome {} else { problems.append("outcome \(result.outcome)") }
    return problems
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

  /// Another load has a request out on the relay, or a resume waits for it.
  static func otherLoadOut(_ driver: SyncDriver, on relay: RelayURL) -> Bool {
    let slices = sliceRequests(driver, on: relay)
    return driver.pending.contains { $0.value.relay == relay && !slices.contains($0.key) }
      || driver.machine.resumeQueue.contains(relay)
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
