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

  /// Below the window no row goes below the oldest coverage: the app never covered that time, so a row there would mark
  /// history, not a hole. Inside the window the window's start counts, as for an author without stored coverage.
  @Test func noRowGoesBelowTheOldestCoverageUnderTheWindow() {
    let (below, _) = Absence.relaunch(coveredUntil: Fix.now - 2 * 3600, since: Fix.now - 3 * 3600)
    #expect(below.machine.windowStart > Fix.now - 2 * 3600)
    #expect(below.machine.gapLowerBounds() == [Fix.authors[0].publicKey: Fix.now - 3 * 3600])
    #expect(Absence.rows(below).first?.lowerBound == Fix.now - 2 * 3600 + 1, "\(Absence.rows(below))")

    let (inside, _) = Absence.relaunch(coveredUntil: Fix.now - 1800, since: Fix.now - 2400)
    #expect(inside.machine.gapLowerBounds().isEmpty)
    #expect(Absence.rows(inside).first?.lowerBound == inside.machine.windowStart, "\(Absence.rows(inside))")
  }

  /// An author the store held nothing for: the first resume stops at its page budget, so the window below its pages is
  /// a row. A relaunch ten minutes later, which loads no row, still shows the window below those pages as a row, from
  /// its own window's start.
  @Test func theRowBelowAFirstResumeCutShortSurvivesARelaunchInsideTheWindow() throws {
    let notes = Fix.notes(0, count: 200, newest: Fix.now + 600 - 10, step: 30)
    var driver = Self.launch(at: Fix.now, coverage: CoverageSnapshot(kinds: SyncConfig().kinds), notes: notes)
    let paged = try #require(driver.machine.coverage.covered(Fix.authors[0].publicKey, on: Fix.relayA).first)
    #expect(paged.lowerBound > driver.machine.windowStart, "the resume stopped at its page budget")
    #expect(Absence.rows(driver).first == driver.machine.windowStart...(paged.lowerBound - 1))
    driver = Self.launch(at: Fix.now + 600, coverage: driver.machine.coverage, notes: notes)
    let rows = Absence.rows(driver)
    #expect(rows.first == driver.machine.windowStart...(paged.lowerBound - 1), "\(rows)")
  }

  /// An author the store held nothing for: the first resume stops at its page budget, then a newer discovery result
  /// drops relay A and adds it again, its coverage loaded the second time holding those pages. The row below them stays.
  @Test func aRelayAddedAgainWithThisRunsPagesKeepsTheRowBelowThem() throws {
    let notes = Fix.notes(0, count: 200, newest: Fix.now - 10, step: 30)
    var driver = Self.launch(at: Fix.now, coverage: CoverageSnapshot(kinds: SyncConfig().kinds), notes: notes)
    let paged = try #require(driver.machine.coverage.covered(Fix.authors[0].publicKey, on: Fix.relayA).first)
    let row = driver.machine.windowStart...(paged.lowerBound - 1)
    #expect(Absence.rows(driver).first == row)
    let empty = CoverageSnapshot(kinds: SyncConfig().kinds)
    driver.send(.routesChanged(Absence.routes([0: [Fix.relayB]], coverage: empty)))
    Absence.answerAll(&driver)
    let again = Absence.reloaded(driver, Fix.relayA)
    #expect(again.covered(Fix.authors[0].publicKey, on: Fix.relayA).first == paged)
    driver.send(.routesChanged(Absence.routes([0: [Fix.relayA]], coverage: again)))
    Absence.answerAll(&driver)
    #expect(Absence.rows(driver).first == row, "\(Absence.rows(driver))")
  }

  /// The coverage this run records does not move the floor during the run. Author 0 has stored coverage on relay A
  /// with a hole below the window; author 1 has none, and its first resume stops at its page budget. Loading the hole's
  /// row also pages author 1 there, below the window; then a newer discovery result moves both authors to relay B and
  /// back, A's coverage loaded again with this run's pages. The one row left still starts at the window's start.
  @Test func thisRunsCoverageDoesNotMoveTheFloorDuringTheRun() throws {
    var driver = SyncDriver()
    let (first, second) = (Fix.authors[0].publicKey, Fix.authors[1].publicKey)
    driver.relayEvents[Fix.relayA] = Fix.notes(1, count: 200, newest: Fix.now - 10, step: 30)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    let stored = Absence.coverage([
      .init(0, Fix.relayA, (Fix.now - 6 * 3600)...(Fix.now - 4 * 3600)),
      .init(0, Fix.relayA, (Fix.now - 2 * 3600)...(Fix.now - 60)),
    ])
    driver.send(.start(Fix.setup([0: [Fix.relayA], 1: [Fix.relayA]], coverage: stored)))
    Absence.answerAll(&driver)
    let paged = try #require(driver.machine.coverage.covered(second, on: Fix.relayA).first)
    #expect(paged.lowerBound > driver.machine.windowStart, "author 1's resume stopped at its page budget")
    let hole = try #require(Absence.rows(driver).first)
    #expect(hole.upperBound < driver.machine.windowStart)
    driver.send(.fillGap(GapFillRequest(hole)))
    Absence.answerAll(&driver)
    #expect(driver.machine.coverage.covered(second, on: Fix.relayA).first?.lowerBound ?? .max < hole.upperBound)
    let row = driver.machine.windowStart...(paged.lowerBound - 1)
    #expect(Absence.rows(driver) == [row])

    var again = CoverageSnapshot(kinds: SyncConfig().kinds)
    for (index, author) in [first, second].enumerated() {
      for range in driver.machine.coverage.covered(author, on: Fix.relayA) {
        again.record(
          CoverageInterval(
            relay: Fix.relayA, shape: Absence.shape(index), since: range.lowerBound, until: range.upperBound))
      }
    }
    let empty = CoverageSnapshot(kinds: SyncConfig().kinds)
    driver.send(.routesChanged(Absence.routes([0: [Fix.relayB], 1: [Fix.relayB]], coverage: empty)))
    Absence.answerAll(&driver)
    driver.send(.routesChanged(Absence.routes([0: [Fix.relayA], 1: [Fix.relayA]], coverage: again)))
    Absence.answerAll(&driver)
    #expect(Absence.rows(driver) == [row], "\(Absence.rows(driver))")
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
      Absence.Covered(0, Fix.relayA, (Fix.now - 70 * day)...(Fix.now - 69 * day)),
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
