import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// What goes out first at each relay, and what waits (spec, "Posting": a thread arrives in order).
struct OutboxLineTests {
  private typealias Driver = OutboxDriver
  private static let relay = Driver.relayA
  private static let account = TestSigner(label: "outbox-line")

  private static func answer(_ post: Event?, to root: Event?, _ number: Int) -> Event {
    let tags = [root.map { ["e", $0.id.hex, "", "root"] }, post.map { ["e", $0.id.hex, "", "reply"] }]
    return account.sign(
      createdAt: Driver.start + Int64(number), kind: 1, tags: tags.compactMap(\.self).map { NostrKit.Tag($0) },
      content: "post \(number)")
  }

  private static func thread(_ count: Int) -> [Event] {
    var posts: [Event] = []
    for number in 0..<count { posts.append(answer(posts.last, to: posts.first, number)) }
    return posts
  }

  private static func heart(for post: Event) -> Event {
    account.sign(createdAt: Driver.start + 100, kind: 7, tags: [["e", post.id.hex]], content: "+")
  }

  private static func sent(_ commands: [OutboxMachine.Command]) -> [EventID] {
    commands.compactMap { if case .send(let id, relay) = $0 { id } else { nil } }
  }

  /// Answers each event as it comes until none is left on its way, and returns them in order.
  private static func takeAll(_ first: [EventID], _ driver: inout OutboxDriver) -> [EventID] {
    var (order, next) = (first, first)
    while let id = next.first {
      next = sent(driver.commands(.answered(relay, id, accepted: true, reason: RelayReason(""))))
      order += next
    }
    return order
  }

  private static func limit(_ event: Event, _ driver: inout OutboxDriver) -> [EventID] {
    sent(driver.commands(.answered(relay, event.id, accepted: false, reason: RelayReason("rate-limited: slow down"))))
  }

  @Test func aThreadOfOneSecondGoesOutInOrderAfterALostPath() {
    var driver = Driver()
    let posts = Self.thread(25)
    driver.feed(.online(false))
    for post in posts { driver.feed(.added(driver.entry(post, relays: [Self.relay]))) }
    #expect(Self.takeAll(Self.sent(driver.commands(.online(true))), &driver) == posts.map(\.id))
    #expect(driver.machine.entries.isEmpty)
    // Posts with one date keep the order they were stored in, over a relaunch too.
    let twins = (0..<8).map { Self.account.sign(createdAt: Driver.start, kind: 1, content: "twin \($0)") }
    let stored = twins.map { driver.entry($0, relays: [Self.relay]) }
    #expect(Self.takeAll(Self.sent(driver.commands(.restored(stored))), &driver) == twins.map(\.id))
  }

  @Test func anAnswerWaitsForItsPostAndEverythingElsePasses() {
    var driver = Driver()
    let posts = Self.thread(3)
    for post in posts { driver.feed(.added(driver.entry(post, relays: [Self.relay]))) }
    driver.feed(.status(Self.relay, .open, asksUser: false))
    let heart = Self.heart(for: posts[1])
    let other = Self.answer(nil, to: nil, 90)
    for event in [heart, other] { driver.feed(.added(driver.entry(event, relays: [Self.relay]))) }
    // The first post fails for now: its answers wait with it, the others go.
    let next = Self.sent(
      driver.commands(.answered(Self.relay, posts[0].id, accepted: false, reason: RelayReason("error: disk"))))
    #expect(Self.takeAll(next, &driver) == [other.id, heart.id])
    #expect(driver.machine.shown[posts[2].id]?.isUnderWay == true)
    // Refused for good, or its days are over: nothing to wait for.
    driver.now = .seconds(30)
    #expect(Self.sent(driver.commands(.timer)) == [posts[0].id])
    let refused = driver.commands(
      .answered(Self.relay, posts[0].id, accepted: false, reason: RelayReason("blocked: spam")))
    #expect(Self.takeAll(Self.sent(refused), &driver) == [posts[1].id, posts[2].id])
  }

  @Test func aPostGivenUpHoldsItsAnswersNoLonger() {
    var driver = Driver()
    let posts = Self.thread(2)
    driver.feed(.added(driver.entry(posts[0], relays: [Self.relay])))
    driver.answer(Self.relay, posts[0], false, "error: disk")
    driver.now = .seconds(3600)
    driver.feed(.added(driver.entry(posts[1], relays: [Self.relay])))
    driver.answer(Self.relay, posts[0], false, "error: disk")
    driver.now = .seconds(OutboxMachine.lifetime)
    #expect(Self.sent(driver.commands(.timer)) == [posts[1].id])
    #expect(driver.status(posts[0]) == .failed)
  }

  /// The post's own relays are not known yet, and the one its answer goes to may be among them.
  @Test func anAnswerWaitsWhileItsPostsRelaysAreLookedUp() {
    var driver = Driver()
    let posts = Self.thread(2)
    driver.feed(.added(driver.entry(posts[0], relays: [], isPlanned: false)))
    #expect(driver.feed(.added(driver.entry(posts[1], relays: [Self.relay]))).isEmpty)
    #expect(Self.sent(driver.commands(.planned(posts[0].id, [Self.relay]))) == [posts[0].id])
  }

  /// It stops everything there, whoever it answered, and only the oldest is tried again.
  @Test func aLimitStopsTheRelaysLineUntilItTakesOneAgain() {
    var driver = Driver()
    let posts = Self.thread(3)
    let heart = Self.heart(for: posts[0])
    for event in posts + [heart] { driver.feed(.added(driver.entry(event, relays: [Self.relay]))) }
    #expect(Self.limit(posts[0], &driver).isEmpty)
    #expect(driver.machine.shown.values.allSatisfy { $0.relays[0].reason.map(UnsentReason.init) == .limited })
    var tries: [Int64] = []
    while driver.now < .seconds(1800), let next = driver.timer {
      driver.now = max(driver.now, next)
      guard Self.sent(driver.commands(.timer)) == [posts[0].id] else { continue }
      tries.append(driver.now.milliseconds / 1000)
      // Neither a path that returned nor something new asks sooner.
      #expect(Self.limit(posts[0], &driver).isEmpty)
      driver.feed(.online(false))
      #expect(driver.feed(.online(true)).isEmpty)
    }
    #expect(tries.prefix(9) == [10, 30, 70, 150, 270, 390, 510, 630, 870])
    #expect(driver.relay(Self.relay, of: posts[0])?.attempts == 0, "a limit is no failure of the post")
    #expect(driver.machine.shown[posts[1].id]?.isUnderWay == true, "no relay has it")
    while Self.sent(driver.commands(.timer)).isEmpty, let next = driver.timer { driver.now = max(driver.now, next) }
    let opened = driver.commands(.answered(Self.relay, posts[0].id, accepted: true, reason: RelayReason("")))
    #expect(Self.takeAll(Self.sent(opened), &driver) == [posts[1].id, posts[2].id, heart.id])
  }

  /// A relay that takes a few and stops again is not asked from the start each time: it would refuse more than it takes.
  @Test func aLimitThatComesBackWaitsAsLongAsTheLastOneTook() {
    var driver = Driver()
    let posts = Self.thread(3)
    for post in posts { driver.feed(.added(driver.entry(post, relays: [Self.relay]))) }
    _ = Self.limit(posts[0], &driver)
    for second in [10, 30] as [Int64] {
      driver.now = .seconds(second)
      #expect(Self.sent(driver.commands(.timer)) == [posts[0].id])
      if second == 10 { _ = Self.limit(posts[0], &driver) }
    }
    driver.answer(Self.relay, posts[0], true)
    _ = Self.limit(posts[1], &driver)
    #expect(driver.advance(to: .seconds(59)).isEmpty)
    #expect(driver.advance(to: .seconds(60)).map(\.seconds) == [60])
  }

  /// The app connected there too often lately, or the relay said so: the event waits, and that is no attempt. A session
  /// that closes meanwhile, as this event's own does, asks nobody again.
  @Test func anEventWaitsForARelayNobodyMayConnectTo() {
    var driver = Driver()
    let post = Self.answer(nil, to: nil, 0)
    driver.feed(.added(driver.entry(post, relays: [Self.relay])))
    let hold = ConnectionHold(until: .seconds(40), reason: .refused)
    let held = driver.commands(.heldBack(Self.relay, hold))
    #expect(held.contains(.withdraw(post.id, Self.relay)) && Self.sent(held).isEmpty)
    #expect(Self.sent(driver.commands(.sessionClosed(Self.relay))).isEmpty)
    #expect(driver.relay(Self.relay, of: post)?.attempts == 0)
    #expect(driver.machine.shown[post.id]?.relays.first?.reason.map(UnsentReason.init) == .limited)
    #expect(driver.advance(to: .seconds(60)).map(\.seconds) == [40])
    #expect(driver.machine.shown[post.id]?.relays.first?.reason == nil)
  }

  /// Nobody can be reached there: that was the try of everything that waits for the relay, or each would open a
  /// connection of its own.
  @Test func aRelayOutOfReachIsTriedOnceForAll() {
    var driver = Driver()
    let posts = (0..<5).map { Self.answer(nil, to: nil, $0) }
    for post in posts { driver.feed(.added(driver.entry(post, relays: [Self.relay]))) }
    driver.feed(.status(Self.relay, .connecting, asksUser: false))
    #expect(Self.sent(driver.commands(.status(Self.relay, .waiting, asksUser: false))).isEmpty)
    #expect(posts.allSatisfy { driver.relay(Self.relay, of: $0)?.attempts == 1 })
    #expect(driver.advance(to: .seconds(30)).count == 1)
  }
}
