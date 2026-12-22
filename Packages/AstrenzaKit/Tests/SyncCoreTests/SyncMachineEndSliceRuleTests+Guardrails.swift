import AstrenzaCore
import NostrKit
import RelayCore
import Testing

@testable import SyncCore

// The guardrails' rules: back-off, the empty run, the end's position and the waits.
extension SyncMachineEndSliceRuleTests {
  // MARK: - Back-off

  /// Relay B closes the first slice: for 30 seconds the end's slices leave it out (its author's part is a hole), then
  /// ask it again; it closes again and is left out for 60 seconds.
  static func aRefusingRelayWaitsOutItsBackoff(_ mutant: EndSliceMutant?) -> [String] {
    refusalsInARow(mutant) + aBackoffLearnedMidSliceStopsItsNextPage(mutant).map { "learned mid-slice: \($0)" }
  }

  private static func refusalsInARow(_ mutant: EndSliceMutant?) -> [String] {
    var world = EndWorld([0: [Fix.relayA], 1: [Fix.relayB]], mutant: mutant)
    world.fail(Fix.relayB)
    var problems: [String] = []
    // Seconds after the first slice, and whether relay B may be asked then.
    let steps: [(Int64, Bool)] = [(0, true), (10, false), (35, true), (60, false), (100, true)]
    var elapsed: Int64 = 0
    for (at, asksB) in steps {
      world.advance(at - elapsed)
      elapsed = at
      let sent = world.driver.commands.count
      guard let result = world.step() else { return problems + ["slice at \(at) s did not end"] }
      let askedB = !world.fetches(to: Fix.relayB, after: sent).isEmpty
      if askedB != asksB { problems.append("at \(at) s relay B asked: \(askedB)") }
      if result.outcome != .answered(holes: true, cut: false) { problems.append("at \(at) s: \(result.outcome)") }
    }
    return problems
  }

  /// A slice's request on relay A is out when its time limit ends it; the next slice is asked and its first page goes
  /// out on relay A, out of back-off; then the first request's CLOSED arrives and relay A backs off. The next slice's
  /// answered first page sends no next page to relay A, which keeps what that page proved.
  static func aBackoffLearnedMidSliceStopsItsNextPage(_ mutant: EndSliceMutant?) -> [String] {
    var world = EndWorld([0: [Fix.relayA]], mutant: mutant)
    world.driver.relayEvents[Fix.relayA] = EndWorld.notes(0, count: 400, step: 30)
    world.driver.autoAnswer = false
    guard let first = world.loader.nextSlice(lowest: world.lowest) else { return ["no slice"] }
    world.driver.send(.loadOlder(first))
    guard let late = firstPending(world.driver) else { return ["the first slice sent nothing"] }
    world.advance(121)
    fireDue(&world)
    guard world.take(1) != nil, world.driver.cancelled.contains(late) else { return ["the time limit did not end it"] }
    guard let next = world.loader.nextSlice(lowest: world.lowest) else { return ["no next slice"] }
    world.driver.send(.loadOlder(next))
    guard let page = firstPending(world.driver) else { return ["the next slice sent nothing"] }
    world.driver.send(.finished(Fix.relayA, late, RequestOutcome(ends: [.closed(RelayReason("error: down"))])))
    guard world.driver.machine.endSlices.backsOff(Fix.relayA, at: world.driver.now) else { return ["no back-off"] }
    let mark = world.driver.commands.count
    world.driver.answer(page)
    var problems: [String] = []
    if !world.fetches(to: Fix.relayA, after: mark).isEmpty { problems.append("a page went out in the back-off") }
    guard let result = world.take(2) else { return problems + ["the next slice did not end"] }
    if case .answered(holes: true, _, _) = result.outcome {} else { problems.append("outcome \(result.outcome)") }
    return problems
  }

  // MARK: - The empty run

  /// Every slice comes back empty, ten seconds apart: the loader stops once the empty run reaches a day, and not
  /// before; asked again it would not go on by itself. With `deadRelay`, author 1's only relay closes every request: its
  /// part of each slice is a hole, the slices still count as empty, the stop says some relays did not answer, and the
  /// dead relay is never asked while it backs off.
  static func anEmptyDayStopsTheLoader(deadRelay: Bool, _ mutant: EndSliceMutant?) -> [String] {
    var world = EndWorld(deadRelay ? [0: [Fix.relayA], 1: [Fix.relayB]] : [0: [Fix.relayA]], mutant: mutant)
    if deadRelay { world.fail(Fix.relayB) }
    var problems: [String] = []
    for index in 0..<10 {
      guard case .idle = world.loader.state else { break }
      let backingOff = world.driver.machine.endSlices.backsOff(Fix.relayB, at: world.driver.now)
      let sent = world.driver.commands.count
      guard world.step() != nil else { return problems + ["slice \(index) did not end"] }
      if backingOff, !world.fetches(to: Fix.relayB, after: sent).isEmpty {
        problems.append("slice \(index) asked the dead relay in its back-off")
      }
      let reached = world.loader.emptyRun >= EndLoader.emptyStop
      if case .stopped = world.loader.state, !reached { problems.append("stopped before a day at slice \(index)") }
      world.advance(10)
    }
    guard case .stopped(let back, let holes) = world.loader.state else {
      return problems + ["not stopped after ten empty slices: \(world.loader.state), run \(world.loader.emptyRun)"]
    }
    if back != world.loader.askedDownTo {
      problems.append("stopped at \(back), asked down to \(String(describing: world.loader.askedDownTo))")
    }
    if holes != deadRelay { problems.append("holes \(holes)") }
    if world.loader.asksByItself(now: world.driver.now, pathAvailable: true, foreground: true) {
      problems.append("the stopped loader asks by itself")
    }
    return problems
  }

  // MARK: - The end's position

  /// An empty slice, a cut one and one more: each slice after the first starts at the second below the lower end of the
  /// one before, whatever it brought; the first starts at the lowest post's second, included.
  static func eachSliceStartsJustBelowTheLast(_ mutant: EndSliceMutant?) -> [String] {
    var config = Fix.config
    config.gapPages = 2
    var world = EndWorld([0: [Fix.relayA]], config: config, mutant: mutant)
    // Nothing in the first hour below the lowest post; then a post a minute, more than two pages.
    world.driver.relayEvents[Fix.relayA] = EndWorld.notes(0, count: 200, newest: EndWorld.lowest - 3700, step: 60)
    var problems: [String] = []
    for _ in 0..<3 {
      guard world.step() != nil else { return problems + ["a slice did not end"] }
    }
    let requests = world.requests
    let results = world.results
    if requests.first?.through != EndWorld.lowest || results.first?.slice.upperBound != EndWorld.lowest {
      problems.append("the first slice does not start at the lowest post's second")
    }
    for index in 1..<requests.count where requests[index].through != results[index - 1].slice.lowerBound - 1 {
      problems.append(
        "slice \(index) starts at \(requests[index].through), below \(results[index - 1].slice.lowerBound)")
    }
    if !results.contains(where: { $0.outcome == .answered(holes: true, cut: true) }) {
      problems.append("no cut slice: \(results.map(\.outcome))")
    }
    if world.loader.askedDownTo != results.last?.slice.lowerBound {
      problems.append("askedDownTo not the last lower end")
    }
    return problems
  }

  /// The only relay closes the slice: it failed, not empty; the end's position, the empty run and the asked slices stay.
  static func aSliceNoRelayAnsweredFails(_ mutant: EndSliceMutant?) -> [String] {
    var world = EndWorld([0: [Fix.relayA]], mutant: mutant)
    world.fail(Fix.relayA)
    guard let result = world.step() else { return ["the slice did not end"] }
    var problems: [String] = []
    if case .failed = result.outcome {} else { problems.append("outcome \(result.outcome)") }
    if case .failed = world.loader.state {} else { problems.append("loader \(world.loader.state)") }
    if result.askedDownTo != nil || world.loader.askedDownTo != nil { problems.append("the position moved") }
    if world.loader.emptyRun != 0 { problems.append("empty run \(world.loader.emptyRun)") }
    if !world.driver.machine.endSlices.asked.isEmpty { problems.append("the slice counts as asked") }
    return problems
  }

  // MARK: - Waits

  /// On a metered path (or in mobile data mode) a slice whose pieces are all covered runs by itself and sends nothing;
  /// the next one has to send, so it waits for a tap, sending nothing and moving nothing; the tap sends it.
  static func onAMeteredPathOnlyASliceThatSendsWaits(mobileData: Bool, _ mutant: EndSliceMutant?) -> [String] {
    let covered = (EndWorld.lowest - 3600)...EndWorld.lowest
    var world = EndWorld([0: [Fix.relayA]], covered: [.init(0, Fix.relayA, covered)], mutant: mutant)
    world.driver.send(mobileData ? .mobileData(true) : .meteredPath(true))
    let wait: EndWait = mobileData ? .mobileData : .meteredPath
    var problems: [String] = []
    var sent = world.driver.commands.count
    guard let first = world.step() else { return ["the covered slice did not end"] }
    if first.outcome != .answered(holes: false, cut: false) || first.sent || !world.fetches(after: sent).isEmpty {
      problems.append("the covered slice: \(first.outcome), sent \(first.sent)")
    }
    sent = world.driver.commands.count
    guard let second = world.step() else { return problems + ["the second slice did not end"] }
    if second.outcome != .waiting(wait) { problems.append("the second slice: \(second.outcome)") }
    if !world.fetches(after: sent).isEmpty { problems.append("the second slice sent without a tap") }
    if world.loader.askedDownTo != covered.lowerBound { problems.append("the waiting slice moved the position") }
    if world.loader.asksByItself(now: world.driver.now, pathAvailable: true, foreground: true) {
      problems.append("the loader asks by itself on a metered path")
    }
    sent = world.driver.commands.count
    guard let tapped = world.step(tapped: true) else { return problems + ["the tapped slice did not end"] }
    if world.fetches(after: sent).isEmpty || tapped.outcome != .answered(holes: false, cut: false) {
      problems.append("the tapped slice: \(tapped.outcome)")
    }
    return problems
  }

  /// Offline, a slice whose pieces are all covered runs and moves the position; the next has to send, so it waits for
  /// the path, sending nothing. The path back, the loader asks by itself and the slice is sent.
  static func offlineACoveredSliceStillRuns(_ mutant: EndSliceMutant?) -> [String] {
    let covered = (EndWorld.lowest - 3600)...EndWorld.lowest
    var world = EndWorld([0: [Fix.relayA]], covered: [.init(0, Fix.relayA, covered)], mutant: mutant)
    world.driver.send(.networkPath(available: false))
    var problems: [String] = []
    var sent = world.driver.commands.count
    guard let first = world.step() else { return ["the covered slice did not end"] }
    if first.outcome != .answered(holes: false, cut: false) || !world.fetches(after: sent).isEmpty {
      problems.append("offline, the covered slice: \(first.outcome)")
    }
    if world.loader.askedDownTo != covered.lowerBound { problems.append("the covered slice did not move the position") }
    sent = world.driver.commands.count
    guard let second = world.step() else { return problems + ["the second slice did not end"] }
    if second.outcome != .waiting(.offline) || !world.fetches(after: sent).isEmpty {
      problems.append("offline, the second slice: \(second.outcome)")
    }
    if world.loader.asksByItself(now: world.driver.now, pathAvailable: false, foreground: true) {
      problems.append("asks by itself offline")
    }
    world.driver.send(.networkPath(available: true))
    if !world.loader.asksByItself(now: world.driver.now, pathAvailable: true, foreground: true) {
      problems.append("does not ask by itself with the path back")
    }
    sent = world.driver.commands.count
    guard let third = world.step() else { return problems + ["the slice with the path back did not end"] }
    if third.outcome != .answered(holes: false, cut: false) || world.fetches(after: sent).isEmpty {
      problems.append("with the path back: \(third.outcome)")
    }
    return problems
  }

  /// Routes from the default bootstrap relays (index relays among them) for authors 0 and 1, which have no relay list;
  /// author 2's route and the account's own read relays name an index relay as a sync setup may: no slice asks an index
  /// relay.
  static func indexRelaysAreNeverAsked(_ mutant: EndSliceMutant?) -> [String] {
    let index = BootstrapRelays.indexes[0]
    let authors = [0, 1, 2].map { Fix.authors[$0].publicKey }
    var routes = RouteDiscovery.routes(for: Array(authors.prefix(2)), from: RouteInputs())
    routes[authors[2]] = AuthorRoute(author: authors[2], relays: [index, Fix.relayA], source: .relayList)
    var problems: [String] = []
    if routes.values.contains(where: { $0.relays.contains(where: BootstrapRelays.isIndex) && $0.author != authors[2] })
    {
      problems.append("a bootstrap route names an index relay")
    }
    var driver = SyncDriver(config: Fix.config)
    driver.machine.endMutant = mutant
    driver.send(.meteredPath(false))
    driver.send(
      .start(
        SyncSetup(
          account: Fix.account, follows: authors, routes: routes, ownReadRelays: [index],
          coverage: CoverageSnapshot(kinds: SyncConfig().kinds))))
    var world = EndWorld([:])
    world.driver = driver
    world.lowest = driver.machine.windowStart - 1
    let sent = world.driver.commands.count
    for _ in 0..<2 { guard world.step() != nil else { return problems + ["a slice did not end"] } }
    let asked = Set(world.fetches(after: sent).map(\.0))
    if asked.isEmpty { problems.append("no slice asked anything") }
    if asked.contains(where: BootstrapRelays.isIndex) { problems.append("a slice asked an index relay") }
    return problems
  }

  /// Both relays close the first slice (it failed): both back off for 30 seconds. Ten taps in that time find every relay
  /// it needs in back-off: nothing is sent, and neither the position nor the empty run nor the asked slices move. Once
  /// the earliest back-off ended, the loader asks by itself and one slice is sent.
  static func everyRelayInBackoffMovesNothing(_ mutant: EndSliceMutant?) -> [String] {
    var world = EndWorld([0: [Fix.relayA], 1: [Fix.relayB]], mutant: mutant)
    world.fail(Fix.relayA)
    world.fail(Fix.relayB)
    guard let first = world.step(), case .failed = first.outcome else { return ["the first slice did not fail"] }
    world.heal(Fix.relayA)
    world.heal(Fix.relayB)
    let sent = world.driver.commands.count
    var problems = tenTapsInTheBackoff(&world)
    if !world.fetches(after: sent).isEmpty { problems.append("the taps sent") }
    if world.loader.askedDownTo != nil || world.loader.emptyRun != 0 || !world.driver.machine.endSlices.asked.isEmpty {
      problems.append("the taps moved the position or the empty run")
    }
    world.advance(20)
    if !world.loader.asksByItself(now: world.driver.now, pathAvailable: true, foreground: true) {
      problems.append("does not ask by itself once the back-off ended")
    }
    let after = world.driver.commands.count
    guard let next = world.step() else { return problems + ["the slice after the back-off did not end"] }
    if next.outcome != .answered(holes: false, cut: false) || world.fetches(after: after).isEmpty {
      problems.append("after the back-off: \(next.outcome)")
    }
    if world.results.filter(\.sent).count != 2 { problems.append("\(world.results.filter(\.sent).count) slices sent") }
    return problems
  }

  /// Ten taps, a second apart, while every relay backs off until 30 seconds in: each waits for the back-off.
  private static func tenTapsInTheBackoff(_ world: inout EndWorld) -> [String] {
    var problems: [String] = []
    for tap in 1...10 {
      world.advance(1)
      guard let result = world.step(tapped: true) else { return problems + ["tap \(tap) did not end"] }
      guard case .waitingForBackoff(let until) = result.outcome else {
        problems.append("tap \(tap): \(result.outcome)")
        continue
      }
      if until != Instant.zero + .seconds(30) { problems.append("tap \(tap) waits until \(until)") }
      if world.loader.asksByItself(now: world.driver.now, pathAvailable: true, foreground: true) {
        problems.append("tap \(tap): asks by itself in the back-off")
      }
    }
    return problems
  }

  /// The path drops while both relays page the slice: the slice waits for the path, it did not fail, and the position
  /// stays. The path back, the same seconds are asked and answered.
  static func aPathDropMidSliceWaits(_ mutant: EndSliceMutant?) -> [String] {
    var world = EndWorld([0: [Fix.relayA], 1: [Fix.relayB]], mutant: mutant)
    world.driver.autoAnswer = false
    guard let request = world.loader.nextSlice(lowest: world.lowest) else { return ["no slice to ask"] }
    world.driver.send(.loadOlder(request))
    var problems: [String] = []
    if world.driver.pending.count != 2 { problems.append("\(world.driver.pending.count) requests out, not two") }
    world.driver.send(.networkPath(available: false))
    guard let dropped = world.take(1) else { return problems + ["the slice did not end with the path"] }
    if dropped.outcome != .waiting(.offline) { problems.append("the path's drop: \(dropped.outcome)") }
    if world.loader.askedDownTo != nil { problems.append("the position moved") }
    world.driver.autoAnswer = true
    world.driver.send(.networkPath(available: true))
    if !world.loader.asksByItself(now: world.driver.now, pathAvailable: true, foreground: true) {
      problems.append("does not ask by itself with the path back")
    }
    guard let again = world.step() else { return problems + ["the slice did not end with the path back"] }
    if again.slice != dropped.slice || again.outcome != .answered(holes: false, cut: false) {
      problems.append("with the path back: \(again.slice) \(again.outcome)")
    }
    return problems
  }
}
