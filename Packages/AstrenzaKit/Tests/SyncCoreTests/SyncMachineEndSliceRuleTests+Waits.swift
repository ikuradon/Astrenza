import AstrenzaCore
import NostrKit
import RelayCore
import Testing

@testable import SyncCore

// The reports that arrive after a slice's range ended, and the failed writes a range keeps across a restart.
extension SyncMachineEndSliceRuleTests {
  /// Fires the timer of every range whose deadline passed, in the order of the ranges, as the shell's timers would.
  static func fireDue(_ world: inout EndWorld) {
    var fired: Set<Int> = []
    while true {
      let now = world.driver.now
      let due = world.driver.machine.ranges.values.filter { range in
        range.timed && range.deadline <= now && !fired.contains(range.id)
      }
      guard let id = due.map(\.id).min() else { return }
      fired.insert(id)
      world.driver.send(.timer(.range(id)))
    }
  }

  /// Answers every request out that is not a slice's, until none is left.
  static func answerOthers(_ world: inout EndWorld, on relay: RelayURL = Fix.relayA) {
    while true {
      let slices = sliceRequests(world.driver, on: relay)
      let others = world.driver.pending.keys.filter { !slices.contains($0) }
      guard let id = others.min(by: { $0.description < $1.description }) else { return }
      world.driver.answer(id)
    }
  }

  static func busyWorld(_ mutant: EndSliceMutant?) -> EndWorld {
    var world = EndWorld([0: [Fix.relayA]], mutant: mutant)
    world.driver.relayEvents[Fix.relayA] =
      EndWorld.notes(0, count: 20, step: 300) + Fix.notes(0, count: 20, newest: Fix.now - 3700, step: 120)
    world.driver.autoAnswer = false
    return world
  }

  static let windowTap = GapFillRequest((Fix.now - 7200)...(Fix.now - 3601))

  // MARK: - Late reports

  /// A slice's range ends at its time limit with its request out, and a CLOSED for that request arrives after: relay A
  /// backs off by one strike, whether the relay closed it for good, the transport sent it again, or both were reported
  /// for it; an EOSE after the end does not. A failed write reported after a tap stopped the slice cuts the coverage the
  /// tap claimed meanwhile from an answer without that event; a successful one does not.
  static func aLateReportStillReachesItsSlice(_ mutant: EndSliceMutant?) -> [String] {
    var problems: [String] = []
    for late in LateClose.allCases {
      problems += lateClose(late, mutant).map { "\(late): \($0)" }
    }
    for fails in [true, false] {
      problems += lateWrite(fails: fails, mutant).map { "\(fails ? "a failed" : "a successful") write: \($0)" }
    }
    return problems
  }

  enum LateClose: CaseIterable { case closedForGood, sentAgain, sentAgainThenClosed, eose }

  private static func lateClose(_ late: LateClose, _ mutant: EndSliceMutant?) -> [String] {
    var world = busyWorld(mutant)
    guard let request = world.loader.nextSlice(lowest: world.lowest) else { return ["no slice"] }
    world.driver.send(.loadOlder(request))
    guard let id = firstPending(world.driver) else { return ["the slice sent nothing"] }
    world.advance(121)
    fireDue(&world)
    guard world.driver.cancelled.contains(id), world.take(1) != nil else { return ["the time limit did not end it"] }
    if world.driver.machine.endSlices.backsOff(Fix.relayA, at: world.driver.now) { return ["backs off before"] }
    switch late {
    case .closedForGood:
      world.driver.send(.finished(Fix.relayA, id, RequestOutcome(ends: [.closed(RelayReason("error: down"))])))
    case .sentAgain:
      world.driver.send(.requestClosed(Fix.relayA, id, RelayReason("error: too many subscriptions")))
      world.driver.send(.finished(Fix.relayA, id, RequestOutcome(ends: [.cancelled])))
    case .sentAgainThenClosed:
      world.driver.send(.requestClosed(Fix.relayA, id, RelayReason("error: too many subscriptions")))
      world.driver.send(.finished(Fix.relayA, id, RequestOutcome(ends: [.closed(RelayReason("error: down"))])))
    case .eose:
      world.driver.send(.finished(Fix.relayA, id, RequestOutcome(ends: [.eose(hints: nil)])))
    }
    let backsOff = world.driver.machine.endSlices.backsOff(Fix.relayA, at: world.driver.now)
    if backsOff != (late != .eose) { return ["backs off: \(backsOff)"] }
    let strikes = world.driver.machine.endSlices.backoffs[Fix.relayA]?.strikes ?? 0
    if strikes > 1 { return ["\(strikes) strikes for one request"] }
    return world.driver.machine.endSlices.lateRequests.isEmpty ? [] : ["the late request is kept after its end"]
  }

  /// The slice's first page is answered and its second is out when a tap of the same seconds comes, which stops the
  /// slice, and is answered whole by an answer that lacks one of the second page's events; then the second page's
  /// events arrive, that one failing to store or not.
  private static func lateWrite(fails: Bool, _ mutant: EndSliceMutant?) -> [String] {
    var world = busyWorld(mutant)
    guard let request = world.loader.nextSlice(lowest: world.lowest) else { return ["no slice"] }
    let slice = request.slice(unixNow: world.driver.unix)
    world.driver.send(.loadOlder(request))
    guard let first = firstPending(world.driver) else { return ["the slice sent nothing"] }
    world.driver.answer(first)
    guard let second = firstPending(world.driver), let spec = world.driver.pending[second]?.spec else {
      return ["no second page"]
    }
    let events = (world.driver.relayEvents[Fix.relayA] ?? []).filter { event in
      spec.filters.contains { $0.matches(event) }
    }.sorted(by: Event.listedBefore).prefix(5)
    guard let lost = events.dropFirst().first else { return ["the second page holds one event"] }
    world.driver.relayEvents[Fix.relayA]?.removeAll { $0.id == lost.id }
    world.driver.send(.fillGap(GapFillRequest(slice)))
    answerOthers(&world)
    let author = Fix.authors[0].publicKey
    let covered = { (world: EndWorld) in
      world.driver.machine.coverage.covered(author, on: Fix.relayA).contains { $0.contains(lost.createdAt) }
    }
    guard covered(world) else { return ["the tap claimed nothing over the lost event"] }
    guard world.take(1) != nil else { return ["the tap did not stop the slice"] }
    let failed = fails ? [lost.id] : []
    world.driver.send(.events(Fix.relayA, second, Array(events), unstored: failed))
    world.driver.send(.finished(Fix.relayA, second, RequestOutcome(ends: [.cancelled])))
    return covered(world) == !fails ? [] : ["the lost event's second covered: \(covered(world))"]
  }

  /// A range that starts again on its relay, under a new limit or on a replaced session, never claims the second of a
  /// post its relay showed and the store did not write, whether the report came before the restart or after it; a
  /// write that succeeded claims as before (`SyncMachineFailedWriteTests`).
  static func aFailedWriteOutlivesARestart(_ mutant: EndSliceMutant?) -> [String] {
    typealias Traces = SyncMachineFailedWriteTests
    var problems: [String] = []
    for fails in [true, false] {
      let write = fails ? "a failed write" : "a successful write"
      for order in Traces.LimitChange.allCases {
        problems += Traces.limitChanged(order, fails: fails, mutant).map { "\(write), \(order): \($0)" }
      }
      for order in Traces.Replacement.allCases {
        problems += Traces.replaced(order, fails: fails, mutant).map { "\(write), \(order): \($0)" }
      }
    }
    return problems
  }
}
