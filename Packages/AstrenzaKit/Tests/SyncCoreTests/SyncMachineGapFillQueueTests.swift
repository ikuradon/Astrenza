import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import Testing

@testable import SyncCore

/// A fill's queue keeps to what the machine knows when each piece goes out (decision 0002, "Gap load"): a piece waiting
/// in the queue asks only the authors still missing then.
struct SyncMachineGapFillQueueTests {
  typealias Fix = SyncFixtures
  typealias Absence = SyncMachineLongAbsenceTests
  typealias Pieces = SyncMachineGapFillPiecesTests

  // MARK: - A waiting piece asks what is still missing

  /// One open relay. Author 0 has no coverage, so its resume pages the whole window; author 1 covered the window's newer
  /// half. A tap on the window's gap queues author 0's newer half, then both authors' older half. The resume finishes
  /// (a `finish` hint) and its coverage is confirmed before the fill's first piece ends: the older half then asks
  /// author 1 alone. When the resume's coverage write fails, author 0 is still missing there and asked.
  @Test(arguments: [false, true])
  func aWaitingPieceAsksOnlyTheAuthorsStillMissing(failedWrite: Bool) throws {
    var driver = SyncDriver()
    driver.autoAnswer = false
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    let start = Fix.now - Fix.config.initialWindow
    let middle = start + 1800
    driver.send(
      .start(
        Fix.setup(
          [0: [Fix.relayA], 1: [Fix.relayA]],
          coverage: Absence.coverage([.init(1, Fix.relayA, middle...Fix.now)]))))
    let resume = Set(driver.pending.keys)
    try #require(!resume.isEmpty, "no resume pages")
    driver.send(.fillGap(GapFillRequest(start...(Fix.now - 1))))
    let piece = try #require(Set(driver.pending.keys).subtracting(resume).first)
    #expect(driver.pending[piece]?.spec.filters.allSatisfy { Pieces.names($0, 0) && !Pieces.names($0, 1) } == true)
    driver.failsCoverage = { _ in failedWrite }
    while let id = driver.pending.keys.filter({ $0 != piece }).min(by: { $0.description < $1.description }) {
      driver.answer(id, ends: driver.pending[id]?.spec.filters.map { _ in .eose(hints: [.finish]) })
    }
    #expect(driver.machine.ranges.values.allSatisfy { $0.purpose == .gap }, "the resume did not end")
    driver.failsCoverage = { _ in false }
    let sent = driver.commands.count
    Pieces.answerAll(&driver, on: Fix.relayA)
    let older = Pieces.fetches(driver, after: sent).filter { $0.1.since == start }
    #expect(!older.isEmpty, "the older half was not asked")
    #expect(older.allSatisfy { Pieces.names($0.1, 1) }, "author 1 not asked where it is missing")
    #expect(older.contains { Pieces.names($0.1, 0) } == failedWrite, "author 0 asked: \(!failedWrite)")
  }
}
