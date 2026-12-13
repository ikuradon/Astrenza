import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// The hook a later audit uses to withdraw coverage that proved wrong (decision 0005; NIP-77 may only withdraw): a
/// withdrawal never adds a covered second, cuts every shape that may hold the withdrawn events, and survives a claim
/// confirmed after it.
struct CoverageWithdrawTests {
  typealias Fix = SyncFixtures
  static let alice = Fix.authors[0].publicKey
  static let bob = Fix.authors[1].publicKey
  static let homeShape = Filter(authors: [alice, bob], kinds: SyncConfig().kinds).shape

  static func interval(_ shape: FilterShape, _ range: ClosedRange<Int64>, on relay: RelayURL = Fix.relayA)
    -> CoverageInterval
  {
    CoverageInterval(relay: relay, shape: shape, since: range.lowerBound, until: range.upperBound)
  }

  // MARK: - Never adds

  /// Seconds of `ranges` that are not in `before`.
  static func added(_ ranges: [ClosedRange<Int64>], over before: [ClosedRange<Int64>]) -> [ClosedRange<Int64>] {
    ranges.flatMap { GapReport.subtract(before, from: $0) }
  }

  /// Random claims and withdrawals through the recorder: after each withdrawal the home coverage of every author on
  /// every relay holds no second it did not hold before, and none of the withdrawn range for an author it names.
  /// Returns what broke.
  static func neverAdds(seed: UInt64, mutant: CoverageMutant?) -> [String] {
    var generator = SplitMix(seed: seed)
    var recorder = CoverageRecorder(coverage: CoverageSnapshot(kinds: SyncConfig().kinds))
    recorder.mutant = mutant
    var problems: [String] = []
    let relays = [Fix.relayA, Fix.relayB]
    func random(_ bound: Int) -> Int { Int(generator.next() % UInt64(bound)) }
    for step in 0..<200 {
      let relay = relays[random(2)]
      let since = Int64(random(1000))
      let range = since...(since + Int64(random(200)))
      var output: [SyncCommand] = []
      if random(2) == 0 {
        recorder.confirm(Self.interval(Self.homeShape, range, on: relay))
        continue
      }
      let authors = random(3) == 0 ? nil : [random(2) == 0 ? Self.alice : Self.bob]
      let shape = Filter(authors: authors, kinds: [[1], [1, 5, 6], [7]][random(3)]).shape
      let before = recorder.coverage
      recorder.withdraw(Self.interval(shape, range, on: relay), &output)
      if output != [.withdrawCoverage(Self.interval(shape, range, on: relay))] {
        problems.append("step \(step): commands \(output)")
      }
      for author in [Self.alice, Self.bob] {
        let after = recorder.coverage.covered(author, on: relay)
        let more = Self.added(after, over: before.covered(author, on: relay))
        if !more.isEmpty { problems.append("step \(step): \(author) gained \(more)") }
        let named = authors?.contains(author) ?? true
        if named, shape.kinds != [7], after.contains(where: { $0.overlaps(range) }) {
          problems.append("step \(step): \(author) kept part of \(range)")
        }
      }
    }
    return problems
  }

  @Test(arguments: [1, 2, 3] as [UInt64]) func aWithdrawalNeverAddsCoverage(seed: UInt64) {
    #expect(Self.neverAdds(seed: seed, mutant: nil).isEmpty)
  }

  @Test func theMutantThatAddsFails() {
    #expect(!Self.neverAdds(seed: 1, mutant: .withdrawAdds).isEmpty)
  }

  // MARK: - Shapes

  /// Any shape and tag coverage loses the range in every shape that may hold the withdrawn events, and no other.
  @Test func shapeCoverageCutsEveryShapeThatMayHoldTheEvents() {
    var coverage = ShapeCoverage()
    let notes = Filter(authors: [Self.alice], kinds: [1, 5, 6]).shape
    let hashtag = Filter(kinds: [1], tagValues: ["t": ["nostr"]]).shape
    let otherTag = Filter(kinds: [1], tagValues: ["t": ["swift"]]).shape
    let reactions = Filter(authors: [Self.alice], kinds: [7]).shape
    for shape in [notes, hashtag, otherTag, reactions] { coverage.record(Self.interval(shape, 100...400)) }
    coverage.withdraw(Self.interval(Filter(kinds: [1], tagValues: ["t": ["nostr"]]).shape, 200...300))
    let cut: [ClosedRange<Int64>] = [100...199, 301...400]
    #expect(coverage.ranges[Fix.relayA]?[notes] == cut, "an author's notes may carry the tag")
    #expect(coverage.ranges[Fix.relayA]?[hashtag] == cut)
    #expect(coverage.ranges[Fix.relayA]?[otherTag] == cut, "an event tagged with both values matches both shapes")
    #expect(coverage.ranges[Fix.relayA]?[reactions] == [100...400], "other kinds")
  }

  // MARK: - Ordering

  /// A claim asked for before a withdrawal and confirmed after it does not bring the withdrawn range back.
  @Test func aClaimConfirmedAfterAWithdrawalKeepsItWithdrawn() {
    var recorder = CoverageRecorder(coverage: CoverageSnapshot(kinds: SyncConfig().kinds))
    var output: [SyncCommand] = []
    let claim = Self.interval(Self.homeShape, 100...400)
    _ = recorder.recordPaged(claim, sent: Self.homeShape, unstoredNewest: nil, unstored: [], &output)
    recorder.withdraw(Self.interval(Filter(authors: [Self.alice], kinds: [1]).shape, 200...300), &output)
    #expect(recorder.asked.covered(Self.alice, on: Fix.relayA) == [100...199, 301...400])
    recorder.confirm(claim)
    #expect(recorder.coverage.covered(Self.alice, on: Fix.relayA) == [100...199, 301...400])
    #expect(recorder.coverage.covered(Self.bob, on: Fix.relayA) == [100...400])
    #expect(recorder.withdrawals.isEmpty, "kept after every claim was confirmed")
  }

  /// Through the machine: the input withdraws at once and the shell is told to cut the stored coverage; a gap row
  /// comes back for the withdrawn range.
  @Test func theMachineWithdrawsAndTellsTheShell() throws {
    var driver = SyncDriver()
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 2)
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    #expect(driver.machine.homeGaps(unixNow: driver.unix).rows.isEmpty, "the resume left a gap")
    let withdrawn = Self.interval(Filter(authors: [Self.alice], kinds: [1]).shape, (Fix.now - 600)...(Fix.now - 300))
    let commands = driver.send(.withdrawCoverage(withdrawn))
    #expect(commands == [.withdrawCoverage(withdrawn)])
    #expect(driver.machine.homeGaps(unixNow: driver.unix).rows == [withdrawn.since...withdrawn.until])
  }
}
