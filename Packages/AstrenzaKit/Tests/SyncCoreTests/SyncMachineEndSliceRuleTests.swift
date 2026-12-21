import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// The end of the home timeline's slices (decision 0002, "End slices"): what a slice claims, where the end's position
/// and floor stand, and the guardrails. Each rule runs without its mutant and must find nothing wrong, and with its
/// mutant (`EndSliceMutant`) and must find what it guards.
struct SyncMachineEndSliceRuleTests {
  typealias Fix = SyncFixtures
  typealias Covered = EndWorld.Covered

  enum Rule: String, CaseIterable, CustomTestStringConvertible {
    case aCutSliceClaimsOnlyItsTop, askedSlicesAreRangesNotAFloor, aProfilesDepthDoesNotMoveTheFloor
    case anUnreachableAuthorDoesNotMoveTheFloor, oneRequestPerRelayAcrossSlices
    case aRefusingRelayWaitsOutItsBackoff, anEmptyDayStopsTheLoader, eachSliceStartsJustBelowTheLast
    case aSliceNoRelayAnsweredFails, onAMeteredPathOnlyASliceThatSendsWaits, offlineACoveredSliceStillRuns
    case indexRelaysAreNeverAsked, everyRelayInBackoffMovesNothing, aPathDropMidSliceWaits
    case onlyATappedSliceGoesOnOnACostlyPath, noSliceAsksASecondTwice, aSliceWaitsForEveryOtherLoadOnItsRelay
    case aSliceWaitsForATapInTheWindow, aSliceWaitsForTheEarliestBackoff, waitingNeverCountsTowardTheTimeLimit
    case aLateReportStillReachesItsSlice, aFailedWriteOutlivesARestart

    var mutant: EndSliceMutant {
      switch self {
      case .aCutSliceClaimsOnlyItsTop: .sliceClaimsBelowFetched
      case .askedSlicesAreRangesNotAFloor: .sliceAsFloor
      case .aProfilesDepthDoesNotMoveTheFloor: .floorFollowsProfile
      case .anUnreachableAuthorDoesNotMoveTheFloor: .floorFollowsReachability
      case .oneRequestPerRelayAcrossSlices: .endSlicesInParallel
      case .aRefusingRelayWaitsOutItsBackoff: .endIgnoresBackoff
      case .anEmptyDayStopsTheLoader: .endNeverStops
      case .eachSliceStartsJustBelowTheLast: .endSliceRepeats
      case .aSliceNoRelayAnsweredFails: .endFailureAsEmpty
      case .onAMeteredPathOnlyASliceThatSendsWaits: .endSliceOnMeteredPath
      case .offlineACoveredSliceStillRuns: .coveredSliceWaitsOffline
      case .indexRelaysAreNeverAsked: .endAsksIndexRelay
      case .everyRelayInBackoffMovesNothing: .endBackoffSliceAsEmpty
      case .aPathDropMidSliceWaits: .pathDropAsFailed
      case .onlyATappedSliceGoesOnOnACostlyPath: .sliceForgetsItsTap
      case .noSliceAsksASecondTwice: .endSliceRepeatsLowerSecond
      case .aSliceWaitsForEveryOtherLoadOnItsRelay, .aSliceWaitsForATapInTheWindow: .sliceIgnoresOtherLoads
      case .aSliceWaitsForTheEarliestBackoff: .backoffUntilLatest
      case .waitingNeverCountsTowardTheTimeLimit: .sliceWaitCountsTowardLimit
      case .aLateReportStillReachesItsSlice: .lateReportDropped
      case .aFailedWriteOutlivesARestart: .failedWriteForgottenOnRestart
      }
    }

    var testDescription: String { rawValue }

    func run(_ mutant: EndSliceMutant?) -> [String] {
      SyncMachineEndSliceRuleTests.checks[self].map { $0(mutant) } ?? ["no check for \(self)"]
    }
  }

  typealias Check = @Sendable (EndSliceMutant?) -> [String]
  static let checks: [Rule: Check] = [
    .aCutSliceClaimsOnlyItsTop: aCutSliceClaimsOnlyItsTop,
    .askedSlicesAreRangesNotAFloor: askedSlicesAreRangesNotAFloor,
    .aProfilesDepthDoesNotMoveTheFloor: aProfilesDepthDoesNotMoveTheFloor,
    .anUnreachableAuthorDoesNotMoveTheFloor: anUnreachableAuthorDoesNotMoveTheFloor,
    .oneRequestPerRelayAcrossSlices: oneRequestPerRelayAcrossSlices,
    .aRefusingRelayWaitsOutItsBackoff: aRefusingRelayWaitsOutItsBackoff,
    .anEmptyDayStopsTheLoader: {
      anEmptyDayStopsTheLoader(deadRelay: false, $0) + anEmptyDayStopsTheLoader(deadRelay: true, $0)
    },
    .eachSliceStartsJustBelowTheLast: eachSliceStartsJustBelowTheLast,
    .aSliceNoRelayAnsweredFails: aSliceNoRelayAnsweredFails,
    .onAMeteredPathOnlyASliceThatSendsWaits: {
      onAMeteredPathOnlyASliceThatSendsWaits(mobileData: false, $0)
        + onAMeteredPathOnlyASliceThatSendsWaits(mobileData: true, $0)
    },
    .offlineACoveredSliceStillRuns: offlineACoveredSliceStillRuns,
    .indexRelaysAreNeverAsked: indexRelaysAreNeverAsked,
    .everyRelayInBackoffMovesNothing: everyRelayInBackoffMovesNothing,
    .aPathDropMidSliceWaits: aPathDropMidSliceWaits,
    .onlyATappedSliceGoesOnOnACostlyPath: onlyATappedSliceGoesOnOnACostlyPath,
    .noSliceAsksASecondTwice: noSliceAsksASecondTwice,
    .aSliceWaitsForEveryOtherLoadOnItsRelay: aSliceWaitsForEveryOtherLoadOnItsRelay,
    .aSliceWaitsForATapInTheWindow: aSliceWaitsForATapInTheWindow,
    .aSliceWaitsForTheEarliestBackoff: aSliceWaitsForTheEarliestBackoff,
    .waitingNeverCountsTowardTheTimeLimit: waitingNeverCountsTowardTheTimeLimit,
    .aLateReportStillReachesItsSlice: aLateReportStillReachesItsSlice,
    .aFailedWriteOutlivesARestart: aFailedWriteOutlivesARestart,
  ]

  @Test(arguments: Rule.allCases) func theEndKeepsItsRule(_ rule: Rule) {
    let problems = rule.run(nil)
    #expect(problems.isEmpty, "\(problems)")
  }

  @Test(arguments: Rule.allCases) func itsMutantBreaksIt(_ rule: Rule) {
    #expect(!rule.run(rule.mutant).isEmpty, "the mutant \(rule.mutant) went unnoticed")
  }

  /// Every mutant guards at least one rule.
  @Test func everyEndMutantIsGuarded() {
    #expect(Set(Rule.allCases.map(\.mutant)) == Set(EndSliceMutant.allCases))
  }

  // MARK: - Coverage and the floor

  /// Author 0 posts every minute through the first slice, more than two pages reach: the relay stops on its budget, the
  /// slice claims only down to the oldest post its pages fetched, and the rest of the slice stays author 0's hole.
  static func aCutSliceClaimsOnlyItsTop(_ mutant: EndSliceMutant?) -> [String] {
    var config = Fix.config
    config.gapPages = 2
    var world = EndWorld([0: [Fix.relayA]], config: config, mutant: mutant)
    world.driver.relayEvents[Fix.relayA] = EndWorld.notes(0, count: 60, step: 60)
    guard let result = world.step() else { return ["the slice did not end"] }
    var problems: [String] = []
    if result.outcome != .answered(holes: true, cut: true) { problems.append("outcome \(result.outcome)") }
    let fetched = (world.driver.relayEvents[Fix.relayA] ?? []).filter { world.driver.stored.contains($0.id) }
    guard let oldest = fetched.map(\.createdAt).min() else { return problems + ["nothing fetched"] }
    let author = Fix.authors[0].publicKey
    if world.driver.machine.coverage.covered(author, on: Fix.relayA).contains(where: { $0.lowerBound < oldest }) {
      problems.append("claimed below the oldest post fetched at \(oldest)")
    }
    if !world.missing(0).contains(where: { $0.contains(result.slice.lowerBound) }) {
      problems.append("no hole at the slice's lower end")
    }
    return problems
  }

  /// One slice below the window: author 0's relay answers it (nothing there), author 1's relay closes it. The gap rows
  /// are author 1's hole in that slice alone: the hours between the window and the slice, which no slice asked, are no
  /// gap.
  static func askedSlicesAreRangesNotAFloor(_ mutant: EndSliceMutant?) -> [String] {
    var world = EndWorld([0: [Fix.relayA], 1: [Fix.relayB]], mutant: mutant)
    world.fail(Fix.relayB)
    guard let result = world.step() else { return ["the slice did not end"] }
    var problems: [String] = []
    if world.rows != [result.slice] { problems.append("rows \(world.rows), not the slice \(result.slice)") }
    if !world.missing(0).isEmpty { problems.append("author 0 has a gap \(world.missing(0))") }
    if world.driver.machine.endSlices.asked != [result.slice] { problems.append("asked slices not the slice") }
    return problems
  }

  /// Author 0's stored coverage reaches three days back (a profile visited), author 1's only the window: the floor is
  /// the window's start, the newer of the two starts. A profile read during the run does not move it either.
  static func aProfilesDepthDoesNotMoveTheFloor(_ mutant: EndSliceMutant?) -> [String] {
    let deep = (Fix.now - 3 * 86_400)...(Fix.now - 3 * 86_400 + 3600)
    var world = EndWorld([0: [Fix.relayA], 1: [Fix.relayA]], covered: [.init(0, Fix.relayA, deep)], mutant: mutant)
    let window = world.driver.machine.windowStart
    var problems: [String] = []
    if world.driver.machine.homeFloor != window {
      problems.append("floor \(String(describing: world.driver.machine.homeFloor)), not the window's start \(window)")
    }
    let shape = Filter(authors: [Fix.authors[1].publicKey], kinds: SyncConfig().kinds).shape
    world.driver.send(
      .coverageRecorded(CoverageInterval(relay: Fix.relayA, shape: shape, since: deep.lowerBound, until: window)))
    if world.driver.machine.homeFloor != window { problems.append("a profile read in the run moved the floor") }
    return problems
  }

  /// Author 0's coverage reaches two days back, author 1 (on relay B) starts at the window: the floor is the window's
  /// start. Relay B fails until it is degraded and author 1 is listed unreachable: the floor stays.
  static func anUnreachableAuthorDoesNotMoveTheFloor(_ mutant: EndSliceMutant?) -> [String] {
    let deep = (Fix.now - 2 * 86_400)...(Fix.now - 2 * 86_400 + 3600)
    var world = EndWorld([0: [Fix.relayA], 1: [Fix.relayB]], covered: [.init(0, Fix.relayA, deep)], mutant: mutant)
    let window = world.driver.machine.windowStart
    let before = world.driver.machine.homeFloor
    for failures in 1...4 {
      var status = SyncDriver.status(.waiting)
      status.failures = failures
      world.driver.send(.relayStatus(Fix.relayB, status))
    }
    world.driver.send(.timer(.replan))
    var problems: [String] = []
    if world.driver.machine.plan.unrouted[Fix.authors[1].publicKey] != .unreachable {
      problems.append("author 1 not unreachable")
    }
    if before != window { problems.append("floor \(String(describing: before)) before") }
    if world.driver.machine.homeFloor != window {
      problems.append("floor \(String(describing: world.driver.machine.homeFloor)) once author 1 is unreachable")
    }
    return problems
  }

  // MARK: - One planned REQ per relay

  static let many = (0..<300).map { TestSigner(label: "end-slice-author-\($0)") }

  /// 300 authors on a relay whose messages hold about 200 of them, half covered over the slice's upper part: the slice's
  /// pieces by author set, the larger planned into two REQs. Two slices asked at once: the second waits for the first.
  /// Never two REQs on the relay in flight.
  static func oneRequestPerRelayAcrossSlices(_ mutant: EndSliceMutant?) -> [String] {
    var driver = SyncDriver(config: Fix.config)
    driver.machine.endMutant = mutant
    driver.autoAnswer = false
    driver.send(
      .relayStatus(Fix.relayA, SyncDriver.status(.open, information: RelayInformation(maxMessageLength: 16_384))))
    driver.send(.meteredPath(false))
    let first = EndSliceRequest(through: EndWorld.lowest, span: 3600)
    let middle = EndWorld.lowest - 1800
    var coverage = CoverageSnapshot(kinds: SyncConfig().kinds)
    var routes: [PublicKey: AuthorRoute] = [:]
    for (index, author) in Self.many.enumerated() {
      routes[author.publicKey] = AuthorRoute(author: author.publicKey, relays: [Fix.relayA], source: .relayList)
      let shape = Filter(authors: [author.publicKey], kinds: SyncConfig().kinds).shape
      coverage.record(CoverageInterval(relay: Fix.relayA, shape: shape, since: Fix.now - 3600, until: Fix.now))
      if index.isMultiple(of: 2) {
        coverage.record(
          CoverageInterval(relay: Fix.relayA, shape: shape, since: middle, until: EndWorld.lowest))
      }
    }
    driver.send(
      .start(SyncSetup(account: Fix.account, follows: Self.many.map(\.publicKey), routes: routes, coverage: coverage)))
    driver.send(.loadOlder(first))
    driver.send(.loadOlder(EndSliceRequest(through: first.through - first.span, span: 3600)))
    var most = 0
    var pieces = 0
    while let id = driver.pending.keys.min(by: { $0.description < $1.description }) {
      most = max(most, driver.pending.values.filter { $0.relay == Fix.relayA }.count)
      pieces = max(pieces, driver.machine.ranges.values.map(\.pager.pieces.count).max() ?? 0)
      driver.answer(id)
    }
    var problems: [String] = []
    if most > 1 { problems.append("\(most) REQs in flight on one relay") }
    if pieces < 2 { problems.append("no range planned into two REQs") }
    if driver.machine.endSlices.results.count != 2 {
      problems.append("\(driver.machine.endSlices.results.count) slices ended")
    }
    return problems
  }
}
