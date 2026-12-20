import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import Testing

@testable import SyncCore

/// The two requests of a fill's part that ask only whether the page before them was cut (decision 0002, "Gap load"):
/// the confirmation below a page's oldest second and the one older post below the range. An empty answer completes the
/// part, which holds only for the authors that page named, so neither drops an author the fill's coverage holds by
/// now: each names the page's authors, or is skipped when none of them is missing.
struct SyncMachineGapFillConfirmationTests {
  typealias Fix = SyncFixtures
  typealias Pieces = SyncMachineGapFillPiecesTests
  typealias Recheck = SyncMachineGapFillPartRecheckTests

  @Test func theConfirmationBelowABusySecondNamesThePagesAuthors() {
    let problems = Self.silentCapProblems(atOldestSecond: false, nil)
    #expect(problems.isEmpty, "\(problems)")
  }

  @Test func theOlderPostBelowABusyOldestSecondNamesThePagesAuthors() {
    let problems = Self.silentCapProblems(atOldestSecond: true, nil)
    #expect(problems.isEmpty, "\(problems)")
  }

  /// Both authors' windows are confirmed while the part pages the busy second again: the confirmation names no author
  /// still missing and is skipped, and the part claims only what its pages proved, above the busy second.
  @Test(arguments: [false, true]) func aConfirmationOfAPageNoAuthorStillMissesIsSkipped(atOldestSecond: Bool) throws {
    let run = try #require(Self.silentCap(atOldestSecond: atOldestSecond, confirmed: [0, 1], nil))
    let fetches = Pieces.fetches(run.driver, after: run.sent).map(\.1)
    #expect(!fetches.contains { $0.until == run.second - 1 }, "the confirmation was asked")
    let claims = run.driver.recorded.filter { $0.until == Fix.now - 1 }
    #expect(!claims.isEmpty && claims.allSatisfy { $0.since == run.second + 1 }, "claims: \(claims)")
    #expect(!run.driver.machine.ranges.values.contains { $0.purpose == .gap } && run.driver.machine.fillQueues.isEmpty)
  }

  /// A relay returns three posts a page, silently (it sends no `max_limit`). One second holds one post of author 0 and
  /// three of author 1, so one of author 1's is never in a page of that second; author 0 has older posts, author 1
  /// none. Both miss the window, paged in one part. Author 0's window is confirmed while the part pages that second
  /// again: the request after it, the confirmation below the second (or, when the second is the range's oldest, the
  /// one older post below the range) still names author 0, whose older posts prove the page cut. Narrowed to author 1,
  /// its empty answer would complete the part and claim the second without the post never fetched.
  static func silentCapProblems(atOldestSecond: Bool, _ mutant: GapFillMutant?) -> [String] {
    guard let run = silentCap(atOldestSecond: atOldestSecond, confirmed: [0], mutant) else {
      return ["the window is not paged in one part, or the hidden post sorts first"]
    }
    var problems: [String] = []
    // The request right below the busy second confirms the page of it that named both authors.
    let confirmations = Pieces.fetches(run.driver, after: run.sent).map(\.1).filter { $0.until == run.second - 1 }
    if confirmations.isEmpty { problems.append("no confirmation right below the busy second was asked") }
    if confirmations.contains(where: { !Pieces.names($0, 0) }) {
      problems.append("a confirmation dropped the author whose posts prove the page cut")
    }
    let claimed = run.driver.machine.coverage.covered(Fix.authors[1].publicKey, on: Fix.relayA)
      .contains { $0.contains(run.second) }
    if claimed && !run.driver.stored.contains(run.hidden.id) {
      problems.append("the busy second is claimed with a post never fetched")
    }
    return problems
  }

  struct Run {
    var driver: SyncDriver
    /// The commands before the fill's first page was answered.
    var sent: Int
    var second: Int64
    var hidden: Event
  }

  /// The relay and posts above; the windows of `confirmed` are confirmed while the part pages the busy second again,
  /// and every request of the fill is answered. Nil when the setup does not hold.
  static func silentCap(atOldestSecond: Bool, confirmed: [Int], _ mutant: GapFillMutant?) -> Run? {
    let now = Fix.now
    let second = atOldestSecond ? now - 3600 : now - 100
    var driver = Recheck.driver(
      0..<2,
      covered: [.init(0, Fix.relayA, (now - 7200)...(now - 3601)), .init(1, Fix.relayA, (now - 7200)...(now - 3601))],
      mutant: mutant)
    driver.caps[Fix.relayA] = 3
    let lone = Fix.authors[0].sign(createdAt: second, kind: 1, content: "busy second, author 0")
    let busy = (0..<12).map { Fix.authors[1].sign(createdAt: second, kind: 1, content: "busy second \($0)") }
      .sorted(by: Event.listedBefore)
    guard let hidden = busy.last, Event.listedBefore(lone, hidden) else { return nil }
    driver.relayEvents[Fix.relayA] =
      [lone, hidden] + busy.prefix(2) + [
        Fix.authors[0].sign(createdAt: second - 500, kind: 1, content: "older 1"),
        Fix.authors[0].sign(createdAt: second - 600, kind: 1, content: "older 2"),
      ]
    driver.send(.fillGap(GapFillRequest((now - 3600)...(now - 1))))
    guard driver.machine.ranges.values.first(where: { $0.purpose == .gap })?.pager.pieces.count == 1 else {
      return nil
    }
    let sent = driver.commands.count
    // The first page; at the range's oldest second also the page that repeats it.
    for _ in 0..<(atOldestSecond ? 2 : 1) {
      guard let id = Recheck.fillPending(driver).first else { return nil }
      driver.answer(id)
    }
    let authors = confirmed.map { Fix.authors[$0].publicKey }
    let shape = Filter(authors: authors, kinds: driver.machine.config.kinds).shape
    driver.send(.coverageRecorded(CoverageInterval(relay: Fix.relayA, shape: shape, since: now - 3600, until: now)))
    var answered = 0
    while let id = Recheck.fillPending(driver).first, answered < 40 {
      answered += 1
      driver.answer(id)
    }
    return Run(driver: driver, sent: sent, second: second, hidden: hidden)
  }
}
