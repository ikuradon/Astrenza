import AstrenzaCore
import NostrKit
import NostrTestSupport
import Testing

@testable import RelayCore

/// A relay reduced to its answer to one filter: newest first (ties by lower id first, NIP-01), at most `min(limit, cap)`.
struct PagedRelay {
  var events: [Event]
  var cap: Int?
  var hints: (_ returned: [Event], _ matching: [Event]) -> [EOSEHint]? = { _, _ in nil }

  func answer(_ filter: Filter) -> ([Event], RequestOutcome) {
    let matching = events.filter(filter.matches).sorted(by: Event.listedBefore)
    let count = min(filter.limit ?? .max, cap ?? .max)
    let returned = Array(matching.prefix(count))
    return (returned, RequestOutcome(ends: [.eose(hints: hints(returned, matching))]))
  }
}

struct PagerTests {
  static let author = TestSigner(label: "relaycore-pager")
  static let relay = RelayURL("wss://pager.example")
  static let base = Filter(authors: [author.publicKey], kinds: [1])

  static func notes(_ seconds: [Int64]) -> [Event] {
    seconds.enumerated().map { index, second in
      author.sign(createdAt: second, kind: 1, content: "synthetic \(index) at \(second)")
    }
  }

  struct Run {
    var pager: PagerMachine
    var commands: [PagerMachine.Command]
    var fetches: [Filter]
  }

  /// Runs the pager against the relay until it stops; returns its commands and the fetched filters.
  static func run(
    _ relay: PagedRelay, limit: Int, until: Int64 = 2000, since: Int64? = nil, maxLimit: Int? = nil,
    knownCap: Int? = nil
  ) -> Run {
    var filter = base
    filter.since = since
    var pager = PagerMachine(
      relay: Self.relay, filter: filter, until: until, pageLimit: limit, maxLimit: maxLimit, knownCap: knownCap,
      maxPages: 50)
    var commands: [PagerMachine.Command] = []
    var fetches: [Filter] = []
    var pending = pager.handle(.start)
    while let command = pending.first {
      pending.removeFirst()
      commands.append(command)
      if case .fetch(let page) = command {
        fetches.append(page)
        let (events, outcome) = relay.answer(page)
        pending += pager.handle(.page(events, outcome))
      }
    }
    return Run(pager: pager, commands: commands, fetches: fetches)
  }

  static func completed(_ commands: [PagerMachine.Command]) -> [CoverageInterval] {
    commands.compactMap { if case .completed(let interval) = $0 { interval } else { nil } }
  }

  @Test func pagesWithAnInclusiveUntilThenConfirmsWithOldestMinusOne() {
    let events = Self.notes([1900, 1800, 1700, 1600, 1500, 1400, 1300])
    let run = Self.run(PagedRelay(events: events), limit: 3)
    #expect(run.fetches.map(\.until) == [2000, 1700, 1500, 1300, 1299])
    #expect(run.fetches.allSatisfy { $0.limit == 3 && $0.kinds == [1] })
    #expect(run.pager.seen == Set(events.map(\.id)))
    #expect(
      Self.completed(run.commands) == [
        CoverageInterval(relay: Self.relay, shape: Self.base.shape, since: 0, until: 2000)
      ])
    #expect(run.pager.status == .done)
  }

  @Test func fewerThanLimitIsNotEnoughWithoutTheConfirmation() {
    let run = Self.run(PagedRelay(events: Self.notes([1500, 1400])), limit: 10)
    // The first page returns fewer than limit; completion still needs the boundary page and the confirmation.
    #expect(run.fetches.map(\.until) == [2000, 1400, 1399])
    #expect(Self.completed(run.commands).count == 1)
  }

  @Test func aFinishHintCompletesAtOnce() {
    var relay = PagedRelay(events: Self.notes([1500, 1400]))
    relay.hints = { returned, matching in returned.count == matching.count ? [.finish] : [.more] }
    let run = Self.run(relay, limit: 10)
    #expect(run.fetches.count == 1)
    #expect(Self.completed(run.commands).count == 1)
  }

  @Test func moreAndAuthHintsNeverComplete() {
    var relay = PagedRelay(events: Self.notes([1500]))
    relay.hints = { _, _ in [.more] }
    let more = Self.run(relay, limit: 10)
    #expect(Self.completed(more.commands).isEmpty)
    #expect(more.pager.status == .stalled(.relayHasMore))
    relay.hints = { _, _ in [.auth] }
    let auth = Self.run(relay, limit: 10)
    #expect(Self.completed(auth.commands).isEmpty)
    #expect(auth.pager.status == .stalled(.auth))
  }

  @Test func finishNextToAuthOrMoreIsNotFinal() {
    // NIP-67's own example: ["auth", "finish"].
    var relay = PagedRelay(events: Self.notes([1500, 1400]))
    relay.hints = { _, _ in [.auth, .finish] }
    let auth = Self.run(relay, limit: 10)
    #expect(Self.completed(auth.commands).isEmpty)
    #expect(auth.pager.status == .stalled(.auth))
    relay.hints = { _, _ in [.more, .finish] }
    let more = Self.run(relay, limit: 10)
    #expect(Self.completed(more.commands).isEmpty)
    #expect(more.pager.status == .stalled(.relayHasMore))
  }

  @Test func anAuthHintOnTheFirstPageIsStickyThroughHintlessPages() {
    let events = Self.notes([1900, 1800, 1700, 1600])
    var relay = PagedRelay(events: events)
    relay.hints = { returned, _ in returned.contains { $0.createdAt == 1900 } ? [.auth] : nil }
    let run = Self.run(relay, limit: 2)
    #expect(run.pager.seen == Set(events.map(\.id)))
    #expect(Self.completed(run.commands).isEmpty)
    #expect(run.pager.status == .stalled(.auth))
  }

  @Test func aSilentCapBelowTheLimitStillPagesEverything() {
    let events = Self.notes(Array(stride(from: 1900, through: 1000, by: -100)))
    let run = Self.run(PagedRelay(events: events, cap: 2), limit: 5)
    #expect(run.pager.seen == Set(events.map(\.id)))
    #expect(run.pager.capEstimate == 2)
    #expect(Self.completed(run.commands).count == 1)
  }

  @Test func aSecondAboveTheSilentCapStaysPartial() {
    let events = Self.notes([1900, 1800, 1700, 1700, 1700, 1700, 1600])
    let run = Self.run(PagedRelay(events: events, cap: 2), limit: 5)
    #expect(Self.completed(run.commands).isEmpty)
    #expect(run.pager.status == .stalled(.saturatedSecond(1700)))
  }

  @Test func aSecondAboveTheRequestedLimitStaysPartial() {
    let events = Self.notes([1900, 1500, 1500, 1500, 1500, 1500, 1200])
    let run = Self.run(PagedRelay(events: events), limit: 3)
    #expect(Self.completed(run.commands).isEmpty)
    #expect(run.pager.status == .stalled(.saturatedSecond(1500)))
  }

  @Test func aSaturatedSecondIsReportedEvenWhenTheRelaySaysMore() {
    var relay = PagedRelay(events: Self.notes([1900, 1700, 1700, 1700, 1700, 1600]), cap: 2)
    relay.hints = { returned, matching in returned.count == matching.count ? [.finish] : [.more] }
    let run = Self.run(relay, limit: 5)
    #expect(Self.completed(run.commands).isEmpty)
    #expect(run.pager.status == .stalled(.saturatedSecond(1700)))
  }

  @Test func aSaturatedSecondFoundOnlyByTheConfirmationStaysPartial() {
    // The first page is all one second, cut at a silent cap; nothing tells the cap until the confirmation brings
    // older events.
    let events = Self.notes([1700, 1700, 1700, 1600, 1500])
    let run = Self.run(PagedRelay(events: events, cap: 2), limit: 10)
    #expect(Self.completed(run.commands).isEmpty)
    #expect(run.pager.saturatedSeconds == [1700])
    #expect(run.pager.status == .stalled(.saturatedSecond(1700)))
  }

  @Test func theAdvertisedMaxLimitIsTheCapEstimate() {
    // The relay clamps every page to max_limit 3; a boundary second with 4 events must not look complete.
    let events = Self.notes([1500, 1500, 1500, 1500])
    let run = Self.run(PagedRelay(events: events, cap: 3), limit: 10, maxLimit: 3)
    #expect(run.pager.capEstimate == 3)
    #expect(run.fetches.allSatisfy { $0.limit == 3 })
    #expect(Self.completed(run.commands).isEmpty)
    #expect(run.pager.status == .stalled(.saturatedSecond(1500)))
  }

  @Test func aBoundaryAtSinceIsStillConfirmedAgainstOlderHistory() {
    // Resuming down to earlier coverage: the cut second is `since` itself, and older events exist below it.
    let events = Self.notes([1500, 1500, 1500, 1500, 1200, 1100])
    let run = Self.run(PagedRelay(events: events, cap: 2), limit: 10, since: 1500)
    #expect(Self.completed(run.commands).isEmpty)
    #expect(run.pager.status == .stalled(.saturatedSecond(1500)))
    #expect(run.pager.provenCap == 2)
  }

  @Test func aBoundaryAtSinceWithOlderHistoryAndNoCapCompletes() {
    let events = Self.notes([1900, 1500, 1500, 1200])
    let run = Self.run(PagedRelay(events: events), limit: 10, since: 1500)
    #expect(run.fetches.last?.since == nil)
    #expect(run.pager.seen.count == 3)
    #expect(Self.completed(run.commands).map(\.since) == [1500])
  }

  @Test func aSeededCapCatchesACutSecondThatIsTheOldestHistory() {
    // Without older history nothing on this relay can prove the cut ...
    let events = Self.notes([1500, 1500, 1500])
    let unseeded = Self.run(PagedRelay(events: events, cap: 2), limit: 10)
    #expect(Self.completed(unseeded.commands).count == 1)  // The recorded known limit (decision 0002).
    // ... but a cap the relay showed earlier does.
    let seeded = Self.run(PagedRelay(events: events, cap: 2), limit: 10, knownCap: 2)
    #expect(Self.completed(seeded.commands).isEmpty)
    #expect(seeded.pager.status == .stalled(.saturatedSecond(1500)))
  }

  @Test func aProvenCapIsReportedForLaterPagers() {
    let events = Self.notes(Array(stride(from: 1900, through: 1000, by: -100)))
    let run = Self.run(PagedRelay(events: events, cap: 2), limit: 5)
    #expect(run.pager.provenCap == 2)
    #expect(Self.run(PagedRelay(events: events), limit: 5).pager.provenCap == nil)
  }

  @Test func observedPageCapsKeepTheSmallestAndExpire() {
    var caps = ObservedPageCaps()
    caps.record(5, relay: Self.relay, at: .zero)
    caps.record(3, relay: Self.relay, at: .seconds(10))
    caps.record(4, relay: Self.relay, at: .seconds(20))
    #expect(caps.cap(relay: Self.relay, now: .seconds(30)) == 3)
    #expect(caps.cap(relay: RelayURL("wss://other.example"), now: .seconds(30)) == nil)
    #expect(caps.cap(relay: Self.relay, now: .seconds(10) + LearnedLimits.lifetime) == nil)
  }

  @Test func sameSecondEventsAreNotLostAtAPageBoundary() {
    // The first page ends inside second 1800; the inclusive boundary page picks up its other event.
    let events = Self.notes([1900, 1850, 1800, 1800, 1700])
    let run = Self.run(PagedRelay(events: events), limit: 3)
    #expect(run.fetches.map(\.until) == [2000, 1800, 1700, 1699])
    #expect(run.pager.seen == Set(events.map(\.id)))
    #expect(Self.completed(run.commands).count == 1)
  }

  @Test func aSingleEventAndAnEmptyRelayComplete() {
    #expect(Self.completed(Self.run(PagedRelay(events: Self.notes([1234])), limit: 10).commands).count == 1)
    let empty = Self.run(PagedRelay(events: []), limit: 10)
    #expect(empty.fetches.map(\.until) == [2000, 1999])
    #expect(Self.completed(empty.commands).count == 1)
  }

  @Test func sinceBoundsTheRange() {
    let run = Self.run(PagedRelay(events: Self.notes([1900, 1800, 900])), limit: 10, since: 1000)
    #expect(run.fetches.allSatisfy { $0.since == 1000 })
    #expect(Self.completed(run.commands).map(\.since) == [1000])
    #expect(run.pager.seen.count == 2)
  }

  struct StallCase: CustomTestStringConvertible, Sendable {
    let name: String
    let end: ChunkEnd
    let stall: PagerStall
    var testDescription: String { name }
  }

  static let stallCases: [StallCase] = [
    StallCase(name: "timeout", end: .timedOut, stall: .silent),
    StallCase(name: "lost connection", end: .interrupted, stall: .unreachable),
    StallCase(name: "auth-required", end: .closed(RelayReason("auth-required: x")), stall: .auth),
    StallCase(name: "closed", end: .closed(RelayReason("error: x")), stall: .refused("error: x")),
    StallCase(name: "notice", end: .refused("unknown"), stall: .refused("unknown")),
  ]

  @Test(arguments: stallCases)
  func endsOtherThanEOSENeverComplete(_ testCase: StallCase) {
    var pager = PagerMachine(relay: Self.relay, filter: Self.base, until: 2000, pageLimit: 10)
    _ = pager.handle(.start)
    let commands = pager.handle(.page(Self.notes([1500]), RequestOutcome(ends: [testCase.end])))
    #expect(commands == [.stalled(testCase.stall)])
    #expect(pager.handle(.page([], RequestOutcome(ends: [.eose(hints: [.finish])]))).isEmpty)
  }

  @Test func aPageAnsweredInSeveralREQsIsNotMerged() {
    var pager = PagerMachine(relay: Self.relay, filter: Self.base, until: 2000, pageLimit: 10)
    _ = pager.handle(.start)
    let split = RequestOutcome(ends: [.eose(hints: [.finish]), .eose(hints: [.finish])])
    #expect(pager.handle(.page(Self.notes([1500]), split)) == [.stalled(.limitsChanged)])
  }

  @Test func theBudgetStopsEndlessPaging() {
    let events = Self.notes(Array(stride(from: 1999, through: 1980, by: -1)))
    var pager = PagerMachine(relay: Self.relay, filter: Self.base, until: 2000, pageLimit: 2, maxPages: 3)
    var pending = pager.handle(.start)
    while case .fetch(let page) = pending.first {
      let (returned, outcome) = PagedRelay(events: events).answer(page)
      pending = pager.handle(.page(returned, outcome))
    }
    #expect(pager.status == .stalled(.pageBudget))
  }
}
