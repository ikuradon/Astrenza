import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// The account's own posts in Home (decision 0002, "Own posts in Home"): read from the relays it writes to, beside the
/// follows and in none of what is counted or marked for them.
struct OwnAuthorTests {
  typealias Planner = OutboxPlannerTests
  typealias Fix = SyncFixtures

  private static let own = AuthorRoute(author: Fix.account, relays: [Fix.relayC], source: .relayList)

  /// Three follows on a relay of their own and the account alone on relays 8 and 9: alone, it would lose every
  /// comparison of a full budget, and the posts it wrote with another client would never arrive. The last slot of a
  /// tiny budget stays the follows'.
  @Test func aFullBudgetStillReadsOneRelayTheAccountWritesTo() {
    let account = Planner.authors[39]
    let table = [0: [0], 1: [1], 2: [2], 39: [8, 9]]
    func plan(budget: Int) -> OutboxPlan {
      OutboxPlanner.plan(
        OutboxRequest(
          follows: Array(Planner.authors[0..<3]), routes: Planner.routes(table), budget: budget, account: account))
    }
    let full = plan(budget: 3)
    #expect(full.ownAuthor == account && full.relaysByAuthor[account] == [Planner.relay(8)])
    #expect(!full.follows.contains(account) && full.unrouted[account] == nil)
    #expect(full.covered == 2 && full.unrouted == [Planner.authors[2]: .outsideBudget], "the counts are the follows'")
    #expect(plan(budget: 5).relaysByAuthor[account]?.count == 2)

    let tiny = plan(budget: 1)
    #expect(tiny.relays == [Planner.relay(0)] && tiny.ownAuthor == nil && tiny.unrouted[account] == nil)
  }

  /// An account that follows itself is read as a follow; one without a route is not read.
  @Test func anAccountThatFollowsItselfIsAFollow() {
    let account = Planner.authors[0]
    let followed = OutboxPlanner.plan(
      OutboxRequest(follows: [account], routes: Planner.routes([0: [0]]), budget: 4, account: account))
    #expect(followed.ownAuthor == nil && followed.follows == [account] && followed.covered == 1)
    let unknown = OutboxPlanner.plan(
      OutboxRequest(
        follows: [Planner.authors[1]], routes: Planner.routes([1: [1]]), budget: 4, account: account))
    #expect(unknown.ownAuthor == nil && unknown.relaysByAuthor[account] == nil)
  }

  private static func start(
    follows table: [Int: [RelayURL]], coverage: CoverageSnapshot, own events: [Event] = [], answers: Bool = true
  ) -> SyncDriver {
    var driver = SyncDriver()
    driver.autoAnswer = answers
    var setup = Fix.setup(table, coverage: coverage)
    setup.routes[Fix.account] = own
    driver.relayEvents[Fix.relayC] = events
    for relay in [Fix.relayA, Fix.relayC] { driver.send(.relayStatus(relay, SyncDriver.status(.open))) }
    driver.send(.start(setup))
    return driver
  }

  /// The first launch after an update: the store covers the follow for a day and holds nothing covered of the account.
  /// Its time is loaded, and no gap row nor another end of Home comes from it, whether its relay answers or not.
  @Test(arguments: [false, true])
  func anUpdateThatAddsTheAccountMarksNoGap(answers: Bool) {
    let day = (Fix.now - 86_400)...Fix.now
    let coverage = SyncMachineLongAbsenceTests.coverage([.init(0, Fix.relayA, day)])
    let post = TestSigner(label: "sync-account").sign(createdAt: Fix.now - 60, kind: 1, content: "from elsewhere")
    let driver = Self.start(follows: [0: [Fix.relayA]], coverage: coverage, own: [post], answers: answers)
    #expect(driver.submitted(.stream).contains { $0.0 == Fix.relayC && $0.1.filters.first?.authors == [Fix.account] })
    #expect(driver.submitted(.fetch).contains { $0.0 == Fix.relayC }, "the account's posts are not asked for")
    #expect(driver.stored.contains(post.id) == answers)
    #expect(SyncMachineLongAbsenceTests.rows(driver).isEmpty)
    #expect(driver.machine.homeFloor == day.lowerBound)
  }

  /// An account that follows nobody has a Home of its own posts, which starts at the window.
  @Test func anAccountThatFollowsNobodyReadsItsOwnPosts() {
    let driver = Self.start(follows: [:], coverage: CoverageSnapshot(kinds: SyncConfig().kinds))
    #expect(driver.machine.plan.relays == [Fix.relayC])
    #expect(driver.machine.homeFloor == driver.machine.windowStart)
    #expect(SyncMachineLongAbsenceTests.rows(driver).isEmpty)
  }
}
