import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// Gap rows from stored coverage: an author's gaps count from its oldest stored coverage within the reach, so every hole
/// between covered stretches is a row, and a row the user did not load is there again on the next launch and the one
/// after, derived from what the store holds (decision 0005), never from when the sync started.
struct SyncMachineRelaunchGapTests {
  typealias Fix = SyncFixtures
  typealias Absence = SyncMachineLongAbsenceTests

  /// A launch at `unix` from `coverage` (what the store holds), relay A holding `notes` of author 0, every page
  /// answered.
  static func launch(at unix: Int64, coverage: CoverageSnapshot, notes: [Event]) -> SyncDriver {
    var driver = SyncDriver()
    driver.unix = unix
    driver.relayEvents[Fix.relayA] = notes
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    driver.send(.start(Fix.setup([0: [Fix.relayA]], coverage: coverage)))
    Absence.answerAll(&driver)
    return driver
  }

  /// Author 0's notes on relay A, the store's coverage ending three hours before the first launch (the window is one
  /// hour). The first launch's resume pages only its newest pages; the second and the third, ten and twenty minutes
  /// later, page only what is new and load no gap row. The row of the older part of the absence is the same row on
  /// all three, and no note of the absence is ever silent.
  @Test func theRowOfTheOlderPartOfAnAbsenceSurvivesTwoRelaunches() throws {
    let left = Fix.now - 3 * 3600
    let notes = Fix.notes(0, count: 70, newest: Fix.now + 1200 - 10, step: 180)
    let stored = Absence.coverage([.init(0, Fix.relayA, (left - 3600)...left)])
    var driver = Self.launch(at: Fix.now, coverage: stored, notes: notes)
    let older = try #require(Absence.rows(driver).first)
    #expect(older.lowerBound == left + 1)
    #expect(older.lowerBound < driver.machine.windowStart, "the row starts below this launch's window")
    for later in [Fix.now + 600, Fix.now + 1200] {
      driver = Self.launch(at: later, coverage: driver.machine.coverage, notes: notes)
      let rows = Absence.rows(driver)
      #expect(rows.first == older, "the launch at +\(later - Fix.now) s shows \(rows)")
      let silent = Absence.silent(rows, notes.filter { $0.createdAt <= later }, after: left, driver).filter {
        note in
        !driver.machine.coverage.covered(Fix.authors[0].publicKey, on: Fix.relayA).contains {
          $0.contains(note.createdAt)
        }
      }
      #expect(silent.isEmpty, "\(silent.count) notes of the absence are silent at +\(later - Fix.now) s")
    }
  }

  /// Coverage inside the window only: no row below it, also in the window. The app never covered that time, so a row
  /// there would mark history, not a hole (a resume does not page below a relay's coverage either).
  @Test func noRowGoesBelowTheOldestCoverage() {
    let (driver, _) = Absence.relaunch(coveredUntil: Fix.now - 1800, since: Fix.now - 2400)
    #expect(driver.machine.windowStart < Fix.now - 2400)
    #expect(driver.machine.gapLowerBounds() == [Fix.authors[0].publicKey: Fix.now - 2400])
    #expect(Absence.rows(driver).allSatisfy { $0.lowerBound > Fix.now - 1800 }, "\(Absence.rows(driver))")
  }

  /// The time between two stretches covered on route relays is a gap row, wherever each stretch was covered; a relay
  /// that is no route says nothing.
  @Test func aHoleBetweenTwoCoveredStretchesIsARow() {
    var driver = SyncDriver()
    driver.autoAnswer = false
    let coverage = Absence.coverage([
      Absence.Covered(0, Fix.relayA, (Fix.now - 6 * 3600)...(Fix.now - 5 * 3600)),
      Absence.Covered(0, Fix.relayB, (Fix.now - 3 * 3600)...(Fix.now - 2 * 3600)),
      Absence.Covered(0, Fix.relayC, (Fix.now - 7200)...(Fix.now - 1800)),
    ])
    driver.send(.start(Fix.setup([0: [Fix.relayA, Fix.relayB]], coverage: coverage)))
    #expect(
      Absence.rows(driver) == [
        (Fix.now - 5 * 3600 + 1)...(Fix.now - 3 * 3600 - 1), (Fix.now - 2 * 3600 + 1)...(Fix.now + 1),
      ])
  }

  /// A hole inside the reach is a row, from the reach's start up; the time before the reach is none, though the app
  /// covered around it.
  @Test func theReachBoundsTheHoles() {
    var driver = SyncDriver()
    driver.autoAnswer = false
    let day: Int64 = 86_400
    let coverage = Absence.coverage([
      Absence.Covered(0, Fix.relayA, (Fix.now - 10 * day)...(Fix.now - 9 * day)),
      Absence.Covered(0, Fix.relayA, (Fix.now - 2 * day)...(Fix.now - 2 * day + 3600)),
    ])
    driver.send(.start(Fix.setup([0: [Fix.relayA]], coverage: coverage)))
    #expect(driver.machine.reachStart == Fix.now - Absence.reach)
    #expect(
      Absence.rows(driver) == [
        (Fix.now - Absence.reach)...(Fix.now - 2 * day - 1), (Fix.now - 2 * day + 3601)...(Fix.now + 1),
      ])
  }
}
