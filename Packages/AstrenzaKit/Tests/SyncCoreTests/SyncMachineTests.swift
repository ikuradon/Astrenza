import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// The sync machine on its own (R1): every input by hand, fetches answered from fixed events.
struct SyncMachineTests {
  typealias Fix = SyncFixtures

  static func coverage(_ relay: RelayURL, _ authors: [Int], _ range: ClosedRange<Int64>) -> CoverageSnapshot {
    var snapshot = CoverageSnapshot(kinds: SyncConfig().kinds)
    snapshot.record(
      CoverageInterval(
        relay: relay,
        shape: Filter(authors: authors.map { Fix.authors[$0].publicKey }, kinds: SyncConfig().kinds).shape,
        since: range.lowerBound, until: range.upperBound))
    return snapshot
  }

  @Test func startPlansAndResumesEveryRelayWithALiveStream() throws {
    var driver = SyncDriver()
    driver.autoAnswer = false
    driver.send(.start(Fix.setup([0: [Fix.relayA], 1: [Fix.relayB]])))
    #expect(driver.machine.plan.relays.count == 2)
    let live = driver.submitted(.stream)
    #expect(live.count == 2)
    for (_, spec) in live {
      #expect(spec.filters.first?.since == Fix.now - 60, "no coverage: the stream starts 60 s before now")
      #expect(spec.filters.first?.kinds == [1, 5, 6])
    }
    let pages = driver.submitted(.fetch)
    #expect(pages.count == 2)
    #expect(pages.allSatisfy { $0.1.filters.first?.since == Fix.now - 3600 && $0.1.filters.first?.until == Fix.now })
    // The shape of each range is recorded before its first page.
    let firstShape = driver.commands.firstIndex { if case .recordFilterShape = $0 { true } else { false } }
    let firstFetch = driver.commands.firstIndex {
      if case .submit(_, let spec) = $0 { spec.mode == .fetch } else { false }
    }
    let shapeIndex = try #require(firstShape)
    #expect(shapeIndex < (try #require(firstFetch)))
  }

  @Test func liveSinceIsTheSyncedUpperEndMinusTheOverlapAndAFutureEndIsClamped() {
    var driver = SyncDriver()
    driver.autoAnswer = false
    driver.send(
      .start(Fix.setup([0: [Fix.relayA]], coverage: Self.coverage(Fix.relayA, [0], (Fix.now - 900)...(Fix.now - 300)))))
    #expect(driver.submitted(.stream).first?.1.filters.first?.since == Fix.now - 360)
    var future = SyncDriver()
    future.autoAnswer = false
    future.send(
      .start(Fix.setup([0: [Fix.relayA]], coverage: Self.coverage(Fix.relayA, [0], (Fix.now - 900)...(Fix.now + 5000))))
    )
    #expect(future.submitted(.stream).first?.1.filters.first?.since == Fix.now - 60)
  }

  @Test func aResumeCompleteDownToThePreviousCoverageLeavesNoGap() {
    var driver = SyncDriver()
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 3)
    driver.send(
      .start(Fix.setup([0: [Fix.relayA]], coverage: Self.coverage(Fix.relayA, [0], (Fix.now - 900)...(Fix.now - 300)))))
    #expect(driver.reports.contains(.resumed(Fix.relayA, .complete)))
    #expect(driver.recorded.map { $0.since...$0.until } == [(Fix.now - 299)...Fix.now])
    #expect(driver.machine.gaps(in: (Fix.now - 900)...Fix.now).rows.isEmpty)
  }

  @Test func aResumeWithMoreThanOnePageLeavesAGapDownToThePreviousCoverage() {
    var driver = SyncDriver()
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 12, step: 20)
    driver.send(
      .start(Fix.setup([0: [Fix.relayA]], coverage: Self.coverage(Fix.relayA, [0], (Fix.now - 900)...(Fix.now - 600)))))
    let gap = driver.reports.compactMap { report -> ClosedRange<Int64>? in
      if case .resumed(_, .gap(let range)) = report { range } else { nil }
    }
    // Two pages of five (newest page and one more with new events) stop paging: what they fetched is recorded, the
    // rest down to the previous coverage is a gap, as the coverage shows it.
    let oldest = Fix.now - 10 - 8 * 20
    #expect(gap == [(Fix.now - 599)...oldest])
    #expect(driver.recorded.map { $0.since...$0.until } == [(oldest + 1)...Fix.now])
    #expect(driver.machine.gaps(in: (Fix.now - 900)...Fix.now).rows == gap)
  }

  @Test func noCoverageIsRecordedOverAnEventThatWasNotStored() {
    var driver = SyncDriver()
    let notes = Fix.notes(0, count: 3, step: 60)
    driver.relayEvents[Fix.relayA] = notes
    driver.unstored = [notes[1].id]
    driver.send(
      .start(Fix.setup([0: [Fix.relayA]], coverage: Self.coverage(Fix.relayA, [0], (Fix.now - 900)...(Fix.now - 600)))))
    #expect(driver.recorded.map { $0.since...$0.until } == [(notes[1].createdAt + 1)...Fix.now])
    #expect(
      driver.reports.contains { if case .coverageCut(_, _, let ids) = $0 { ids == [notes[1].id] } else { false } })
    #expect(driver.reports.contains(.resumed(Fix.relayA, .gap((Fix.now - 599)...notes[1].createdAt))))
  }

  @Test func reconnectCancelsTheRequeuedStreamAndSendsANewSince() throws {
    var driver = SyncDriver()
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 2)
    driver.autoAnswer = false
    driver.send(
      .start(Fix.setup([0: [Fix.relayA]], coverage: Self.coverage(Fix.relayA, [0], (Fix.now - 900)...(Fix.now - 300)))))
    // The first connection opens while the resume waits for it: no second resume.
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.connecting)))
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    driver.autoAnswer = true
    while let id = driver.pending.keys.first { driver.answer(id) }
    let firstLive = driver.submitted(.stream).first?.1.id
    driver.unix += 120
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.waiting)))
    let liveID = try #require(firstLive)
    #expect(driver.cancelled.contains(liveID), "the stream the session requeued is cancelled")
    // A stream is queued again while the relay waits: it keeps the lazy session's demand for the connection.
    let waiting = try #require(driver.machine.relays[Fix.relayA]?.live)
    #expect(waiting != liveID)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    #expect(driver.cancelled.contains(waiting), "the resume replaces the stream queued while waiting")
    let streams = driver.submitted(.stream)
    #expect(streams.count == 3)
    #expect(driver.machine.relays[Fix.relayA]?.live == streams.last?.1.id)
    // The resume at start completed up to `now`; the new stream starts there minus the overlap.
    #expect(streams.last?.1.filters.first?.since == Fix.now - 60)
    #expect(driver.reports.filter { if case .resumed = $0 { true } else { false } }.count == 2)
  }

  /// A relay is asked for its authors in groups, by where the coverage of each ends: it is waited for until the last.
  @Test func aRelayIsWaitedForUntilItsLastGroupAnswered() {
    var driver = SyncDriver()
    driver.autoAnswer = false
    var coverage = Self.coverage(Fix.relayA, [0], (Fix.now - 900)...(Fix.now - 600))
    coverage.record(CoverageAndDiscoveryTests.interval(Fix.relayA, [1], (Fix.now - 900)...(Fix.now - 300)))
    driver.send(.start(Fix.setup([0: [Fix.relayA], 1: [Fix.relayA]], coverage: coverage)))
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    func answered() -> Int { driver.reports.count { if case .resumed = $0 { true } else { false } } }
    while answered() == 0, let id = driver.pending.keys.first { driver.answer(id) }
    #expect(answered() == 1 && driver.machine.resumingRelays == [Fix.relayA])
    while let id = driver.pending.keys.first { driver.answer(id) }
    #expect(answered() == 2 && driver.machine.resumingRelays.isEmpty)
  }

  @Test func aStalledRangeCancelsItsOutstandingPageRequests() throws {
    var driver = SyncDriver()
    driver.autoAnswer = false
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    let page = try #require(driver.pending.keys.first)
    // An AUTH question opens: the request is held for AUTH in the session; the range stalls and cancels it.
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open, authQuestionOpen: true)))
    #expect(driver.cancelled.contains(page))
    #expect(driver.reports.contains(.rangeStopped(Fix.relayA, (Fix.now - 3600)...Fix.now, .stalled(.auth))))
    #expect(driver.machine.ranges.isEmpty)
  }

  @Test func aRangeStartedWhileAnAuthQuestionIsOpenStallsAtOnce() {
    var driver = SyncDriver()
    driver.autoAnswer = false
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open, authQuestionOpen: true)))
    let before = driver.submitted(.fetch).count
    driver.send(.fillGap(GapFillRequest((Fix.now - 7200)...(Fix.now - 3601))))
    #expect(driver.submitted(.fetch).count == before, "nothing is sent")
    #expect(driver.reports.contains(.rangeStopped(Fix.relayA, (Fix.now - 7200)...(Fix.now - 3601), .stalled(.auth))))
  }

  @Test(arguments: [SyncInput.networkPath(available: false), .background])
  func pathDownAndBackgroundStopPagingAndSayWhy(_ input: SyncInput) {
    let reason: PauseReason = input == .background ? .background : .networkPathDown
    var driver = SyncDriver()
    driver.autoAnswer = false
    driver.send(.start(Fix.setup([0: [Fix.relayA], 1: [Fix.relayB]])))
    let outstanding = Set(driver.pending.keys).union(driver.live.keys)
    driver.send(input)
    #expect(outstanding.isSubset(of: Set(driver.cancelled)))
    #expect(driver.reports.contains(.paused(reason)))
    #expect(
      driver.reports.filter { if case .rangeStopped(_, _, .paused(reason)) = $0 { true } else { false } }.count == 2)
    #expect(driver.machine.ranges.isEmpty && !driver.machine.canPage)
    let fetches = driver.submitted(.fetch).count
    driver.send(.resume)
    driver.send(.fillGap(GapFillRequest((Fix.now - 7200)...Fix.now)))
    #expect(driver.submitted(.fetch).count == fetches, "nothing pages while paused")
    driver.send(input == .background ? .foreground : .networkPath(available: true))
    #expect(driver.submitted(.fetch).count == fetches + 2, "every relay resumes")
  }

  @Test func changedLimitsStartANewPager() throws {
    var driver = SyncDriver()
    driver.autoAnswer = false
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    let first = try #require(driver.pending.keys.first)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open, information: RelayInformation(maxLimit: 2))))
    driver.relayEvents[Fix.relayA] = Fix.notes(0, count: 1)
    driver.answer(first)
    #expect(driver.reports.allSatisfy { if case .rangeStopped = $0 { false } else { true } }, "no stop reported")
    let next = driver.pending.values.first
    #expect(next?.spec.filters.first?.limit == 2, "the new pager plans with max_limit 2")
    #expect(driver.machine.ranges.values.first?.restarts == 1)
  }

  @Test func aRouteThatCannotServeIsReplannedAndItsAuthorsListedWhenNothingElseServes() {
    var driver = SyncDriver()
    driver.autoAnswer = false
    driver.send(.start(Fix.setup([0: [Fix.relayA, Fix.relayB], 1: [Fix.relayA]])))
    let onA =
      driver.pending.filter { $0.value.relay == Fix.relayA }.map(\.key)
      + driver.live.filter {
        $0.value.relay == Fix.relayA
      }.map(\.key)
    driver.send(.routeCannotServe(Fix.relayA, reason: "auth-required"))
    #expect(Set(onA).isSubset(of: Set(driver.cancelled)))
    #expect(driver.machine.plan.relays == [Fix.relayB])
    #expect(driver.machine.plan.unrouted == [Fix.authors[1].publicKey: .cannotServe])
    let gaps = driver.machine.gaps(in: (Fix.now - 100)...Fix.now)
    #expect(gaps.listed == [Fix.authors[1].publicKey: .cannotServe])
    #expect(gaps.missing[Fix.authors[0].publicKey] != nil, "a usable route keeps the author's gap")
  }

  @Test func retentionWaitsForPagingAndHoldsNewRanges() throws {
    var driver = SyncDriver()
    driver.autoAnswer = false
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    driver.send(.requestRetention)
    #expect(!driver.commands.contains(.runRetention), "a range is paging")
    let page = try #require(driver.pending.keys.first)
    driver.answer(page, ends: [.interrupted])
    #expect(driver.commands.last == .runRetention)
    let fetches = driver.submitted(.fetch).count
    driver.send(.fillGap(GapFillRequest((Fix.now - 7200)...(Fix.now - 3601))))
    #expect(driver.submitted(.fetch).count == fetches, "held while retention runs")
    var shrunk = CoverageSnapshot(kinds: SyncConfig().kinds)
    shrunk.record(
      CoverageInterval(
        relay: Fix.relayA, shape: Filter(authors: [Fix.authors[0].publicKey], kinds: [1]).shape, since: 1, until: 2))
    driver.send(.retentionFinished(undecodableShapes: ["{broken"], coverage: shrunk))
    #expect(driver.reports.contains(.undecodableCoverageShape("{broken")))
    #expect(driver.submitted(.fetch).count == fetches + 1, "the held range starts")
  }

  @Test func resumesRunAtMostTheResumeBudgetAtOnce() {
    var config = Fix.config
    config.budget.resume = 1
    var driver = SyncDriver(config: config)
    driver.autoAnswer = false
    driver.send(.start(Fix.setup([0: [Fix.relayA], 1: [Fix.relayB], 2: [Fix.relayC]])))
    #expect(driver.pending.count == 1)
    var answered = 0
    while let id = driver.pending.keys.first, answered < 10 {
      driver.answer(id)
      answered += 1
      #expect(driver.pending.count <= 1)
    }
    #expect(Set(driver.recorded.map(\.relay)) == [Fix.relayA, Fix.relayB, Fix.relayC])
  }

  /// Relays that are down would keep the few places from the one that can answer a pull.
  @Test func aPullAsksTheConnectedRelaysFirst() {
    var config = Fix.config
    config.budget.resume = 1
    var driver = SyncDriver(config: config)
    driver.send(.start(Fix.setup([0: [Fix.relayA], 1: [Fix.relayB], 2: [Fix.relayC]])))
    for relay in [Fix.relayA, Fix.relayB] { driver.send(.relayStatus(relay, SyncDriver.status(.waiting))) }
    driver.send(.relayStatus(Fix.relayC, SyncDriver.status(.open)))
    driver.autoAnswer = false
    driver.unix += 100
    driver.send(.resume)
    #expect(driver.pending.values.map(\.relay) == [Fix.relayC])
  }
}
