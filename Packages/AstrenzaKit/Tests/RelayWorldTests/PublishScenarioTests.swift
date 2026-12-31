import AstrenzaCore
import FakeRelay
import NostrKit
import NostrTestSupport
import RelayCore
import RelayWorld
import Testing

/// Seeded publishing scenarios: our own events, through AUTH for writes and dropped connections.
struct PublishScenarioTests {
  static let account = TestSigner(label: "world-account")

  @Test(arguments: Pool.seeds)
  func everyPublishIsAcceptedOnceAndStoredOnce(seed: UInt64) {
    var random = SeededRandom(seed: seed)
    var config = FakeRelayConfig(url: Pool.url(0))
    config.authRequiredForWrites = random.int64(in: 0...1) == 1
    config.challengeOnConnect = random.int64(in: 0...1) == 1
    var world = World(seed: seed, relays: [WorldRelaySetup(config: config)])
    world.broadcast(.foreground)
    let count = Int(random.int64(in: 3...12))
    let events = (0..<count).map { index in
      Self.account.sign(createdAt: World.epoch + Int64(index), kind: 1, content: "synthetic publish \(index)")
    }
    for event in events {
      world.run(for: .milliseconds(random.int64(in: 0...2000)))
      world.input(.publish(event), to: config.url)
      // Now and then the relay restarts with publishes in flight.
      if random.int64(in: 0...3) == 0 { world.relayDrops(config.url) }
    }
    world.run(for: .minutes(10))
    let relay = config.url
    for event in events {
      #expect(world.records.published[event.id] == [true], "seed \(seed): \(world.records.published[event.id] ?? [])")
      #expect(world.fakes[relay]?.events.filter { $0.id == event.id }.count == 1, "seed \(seed): stored once")
    }
    // Per connection, an event goes out at most twice (once, and once more after AUTH).
    var perConnection: [[String: Int]] = [[:]]
    for line in world.records.log {
      if line.hasSuffix(" \(relay.string) opened") { perConnection.append([:]) }
      if let range = line.range(of: " \(relay.string) > [\"EVENT\",{\"id\":\"") {
        let id = String(line[range.upperBound...].prefix(64))
        perConnection[perConnection.count - 1][id, default: 0] += 1
      }
    }
    #expect(perConnection.allSatisfy { $0.values.allSatisfy { $0 <= 2 } }, "seed \(seed): \(perConnection)")
    if config.authRequiredForWrites {
      #expect(world.fakes[relay]?.unpromptedAuths == 0, "seed \(seed): AUTH before a refusal")
    }
    #expect(world.records.violations.isEmpty, "seed \(seed): \(world.records.violations)")
  }

  /// A relay that wants AUTH and drops each connection after a few messages: with room for one event between the AUTH and
  /// the drop, every event gets through; without room for the AUTH, each is reported as not taken instead of being
  /// sent and dropped for ever.
  @Test(arguments: [1, 3], [1, 2, 3] as [UInt64])
  func aRelayThatDropsAfterAFewMessagesGetsNoEventForEver(messages: Int, seed: UInt64) {
    var config = FakeRelayConfig(url: Pool.url(0))
    config.authRequiredForWrites = true
    config.challengeOnConnect = true
    config.dropAfterMessages = messages
    var world = World(seed: seed, relays: [WorldRelaySetup(config: config)])
    world.broadcast(.foreground)
    let events = (0..<5).map {
      Self.account.sign(createdAt: World.epoch + Int64($0), kind: 1, content: "synthetic queued \($0)")
    }
    for event in events { world.input(.publish(event), to: config.url) }
    world.run(for: .minutes(20))
    for event in events {
      #expect(world.records.published[event.id] == [messages == 3], "\(world.records.published[event.id] ?? [])")
    }
    let sent = world.records.log.count { $0.contains(" \(config.url.string) > [\"EVENT\"") }
    #expect(sent <= 3 * events.count, "\(sent) sends")
  }

  /// 25 posts, each answering the one before, written at once.
  static func thread() -> [Event] {
    var posts: [Event] = []
    for number in 0..<25 {
      let tags = [posts.first.map { ["e", $0.id.hex, "", "root"] }, posts.last.map { ["e", $0.id.hex, "", "reply"] }]
      posts.append(
        account.sign(
          createdAt: World.epoch + Int64(number), kind: 1, tags: tags.compactMap(\.self).map { NostrKit.Tag($0) },
          content: "post \(number)"))
    }
    return posts
  }

  /// A relay that takes ten posts and then two in three minutes, and one that takes eight a minute and says so in other
  /// words: the thread arrives whole and in order, with few refusals.
  @Test(arguments: [
    (FakePostLimit(saved: 10, more: 2, every: 180_000), 12, 30),
    (FakePostLimit(saved: 8, more: 8, every: 60_000, words: "rate-limit: you note too much"), 6, 5),
  ])
  func aThreadArrivesInOrderAtTheRelaysPace(limit: FakePostLimit, refusals: Int, minutes: Int) {
    var config = FakeRelayConfig(url: Pool.url(0))
    config.postLimit = limit
    var world = World(seed: 1, relays: [WorldRelaySetup(config: config)])
    world.broadcast(.foreground)
    let posts = Self.thread()
    world.post(posts, to: [config.url])
    world.run(for: .minutes(Int64(minutes)))
    #expect(world.fakes[config.url]?.events.map(\.content) == posts.map(\.content))
    #expect((world.fakes[config.url]?.limitedPosts ?? .max) <= refusals)
    #expect(world.outbox.entries.isEmpty)
  }

  /// Each post has its time from when it is on its way, not while it waits behind the others.
  @Test func aRelayThatAnswersSlowlyGetsAThreadInOrderAndOnce() {
    let config = FakeRelayConfig(url: Pool.url(0))
    var setup = WorldRelaySetup(config: config)
    setup.publishDelay = .seconds(3)
    var world = World(seed: 1, relays: [setup])
    world.broadcast(.foreground)
    let posts = Self.thread()
    world.post(posts, to: [config.url])
    world.run(for: .seconds(85))
    #expect(world.taken[config.url]?.map(\.event) == posts.map(\.id))
    #expect(world.records.log.count { $0.contains(" > [\"EVENT\"") } == posts.count)
  }
}
