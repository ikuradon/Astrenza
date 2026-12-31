import AstrenzaCore
import FakeRelay
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import Store
import StoreCore
import SyncCore
import Testing

@testable import Sync

/// What the account writes (spec, "Writing", W6): it shows at once, survives a relaunch, and goes out in the background
/// until a relay took it.
@Suite(.serialized, .hangCap)
struct SyncShellOutboxTests {
  typealias Fix = SyncFixtures

  static let index = RelayURL("wss://purplepag.es")
  static let person = Fix.authors[1]

  /// The account writes to `own` and to relay A.
  static let ownList = Fix.account.sign(
    createdAt: Fix.now - 100, kind: 10_002, tags: [["r", Fix.own.string], ["r", Fix.relayA.string, "write"]],
    content: "")

  static func post(_ text: String = "hello", to people: [TestSigner] = []) -> Event {
    Fix.account.sign(createdAt: Fix.now, kind: 1, tags: people.map { ["p", $0.publicKey.hex] }, content: text)
  }

  static func deletion(of event: Event) -> Event {
    Fix.account.sign(createdAt: Fix.now + 1, kind: 5, tags: [["e", event.id.hex], ["k", "1"]], content: "")
  }

  /// The two relays the account writes to and an index relay; the account's list is stored, nothing else is known.
  static func world(
    store: GRDBStore? = nil, own: (inout FakeRelayConfig) -> Void = { _ in },
    relayA: (inout FakeRelayConfig) -> Void = { _ in }, adjust: (inout SyncSettings) -> Void = { _ in }
  ) throws -> SyncTestBed {
    var settings = Fix.settings
    settings.bootstrapRelays.append(index.string)
    adjust(&settings)
    let bed = try SyncTestBed(
      account: Fix.account.publicKey, settings: settings,
      relays: [
        Fix.relay(Fix.own, configure: own), Fix.relay(Fix.relayA, configure: relayA), Fix.relay(Fix.relayC),
        Fix.relay(
          index,
          [person.sign(createdAt: Fix.now - 50, kind: 10_002, tags: [["r", Fix.relayC.string, "read"]], content: "")]),
        Fix.relay(Fix.bootA), Fix.relay(Fix.bootB),
      ],
      store: store)
    _ = try bed.store.insert([try #require(VerifiedEvent(verifying: ownList))], from: nil)
    return bed
  }

  static func holds(_ relay: RelayURL, _ event: Event, in bed: SyncTestBed) -> Bool {
    bed.network.relay(relay)?.events.contains { $0.id == event.id } ?? false
  }

  static func item(_ event: Event, in bed: SyncTestBed) async -> OutboxItem? { await bed.state.outbox[event.id] }

  static func offline(_ bed: SyncTestBed) async {
    await bed.sync.setNetworkPath(NetworkPathStatus(available: false))
    await bed.settle()
  }

  static func online(_ bed: SyncTestBed) async {
    await bed.sync.setNetworkPath(NetworkPathStatus(available: true))
    await bed.settle()
  }

  /// The reply is in the store and in the timelines' feed before any relay heard of it. It reaches the account's write
  /// relays and the read relay of the person it is for, whose list only the index relay has; nothing stays open for long.
  @Test func aReplyShowsAtOnceAndReachesEveryoneItIsFor() async throws {
    let bed = try Self.world()
    var batches = await bed.sync.storedEvents().makeAsyncIterator()
    let reply = Self.post(to: [Self.person])
    try await bed.sync.publish(reply)
    #expect(try bed.store.event(id: reply.id) == reply)
    #expect(await batches.next() == [reply])
    #expect(!Self.holds(Fix.own, reply, in: bed))
    await bed.settle()
    for relay in [Fix.own, Fix.relayA, Fix.relayC] { #expect(Self.holds(relay, reply, in: bed), "\(relay)") }
    #expect(!Self.holds(Self.index, reply, in: bed), "an index relay holds lists, not posts")
    #expect(await bed.state.outbox.isEmpty)
    #expect(try bed.store.outbox(account: Fix.account.publicKey).isEmpty)
    await bed.advancePastIdle()
    #expect(await bed.sync.sessions.isEmpty, "a temporary session stayed open")
  }

  /// Written offline, then the app was closed. The next launch sends it while discovery still waits for its relays.
  @Test func whatWasWrittenOfflineIsSentByTheNextLaunch() async throws {
    let first = try Self.world()
    await Self.offline(first)
    let post = Self.post()
    try await first.sync.publish(post)
    await first.settle()
    #expect(await Self.item(post, in: first)?.status == .waiting)
    await first.sync.stop()
    let second = try Self.world(store: first.store)
    for boot in [Fix.bootA, Fix.bootB, Self.index] {
      second.network.state.withLock { $0.relays[boot]?.config.neverAnswer = true }
    }
    await second.sync.launch()
    await second.settle()
    #expect(await second.sync.discoveryResult == nil, "discovery finished: this shows nothing")
    #expect(Self.holds(Fix.own, post, in: second) && Self.holds(Fix.relayA, post, in: second))
    #expect(await second.state.outbox.isEmpty)
  }

  @Test func whatCannotBeSentIsRefused() async throws {
    let bed = try SyncTestBed(account: Fix.account.publicKey, relays: [Fix.relay(Fix.own)])
    let post = Self.post()
    await #expect(throws: PublishError.noWriteRelays) { try await bed.sync.publish(post) }
    #expect(await bed.sync.writeRelays().isEmpty)
    #expect(try bed.store.event(id: post.id) == nil, "refused, but stored")
    let forged = Event(
      id: post.id, pubkey: post.pubkey, createdAt: post.createdAt, kind: 1, tags: [], content: "changed", sig: post.sig)
    await #expect(throws: PublishError.notVerified) { try await bed.sync.publish(forged) }
    let other = Self.person.sign(createdAt: Fix.now, kind: 1, content: "not mine")
    await #expect(throws: PublishError.otherAccount) { try await bed.sync.publish(other) }
    await bed.sync.stop()
    await #expect(throws: PublishError.stopped) { try await bed.sync.publish(post) }
  }

  /// Both relays refuse for good. The post says so and stays, tries again when asked, and leaves the store and the
  /// timelines when discarded.
  @Test func aPostNoRelayTookCanBeTriedAgainOrDiscarded() async throws {
    let bed = try Self.world(own: { $0.authRequiredForWrites = true }, relayA: { $0.authRequiredForWrites = true })
    let kept = Self.post("kept")
    let discarded = Self.post("discarded")
    for post in [kept, discarded] { try await bed.sync.publish(post) }
    await bed.settle()
    let item = try #require(await Self.item(kept, in: bed))
    #expect(item.status == .failed && item.relay == Fix.own)
    #expect(item.reason?.hasPrefix("auth-required:") == true)
    #expect(try bed.store.event(id: kept.id) != nil)

    var batches = await bed.sync.storedEvents().makeAsyncIterator()
    await bed.sync.discard(discarded.id)
    #expect(try bed.store.event(id: discarded.id) == nil)
    let told = try #require(await batches.next()?.first)
    #expect(told.kind == 5 && told.pubkey == Fix.account.publicKey && told.tags == [["e", discarded.id.hex]])
    #expect(try bed.store.event(id: told.id) == nil, "the timelines are told, nothing is stored")

    bed.network.state.withLock { $0.relays[Fix.relayA]?.config.authRequiredForWrites = false }
    await bed.sync.retry(kept.id)
    await bed.settle()
    #expect(Self.holds(Fix.relayA, kept, in: bed))
    #expect(!Self.holds(Fix.relayA, discarded, in: bed))
    #expect(await bed.state.outbox.isEmpty)
  }

  /// A relay of the home sync is away with the post queued on its session. Discarded, the post must not go out when the
  /// relay comes back.
  @Test func aDiscardedPostIsNotSentAfterAReconnect() async throws {
    let bed = try SyncWorld.twoRelays(budget: 3)
    bed.network.store([Self.ownList], on: Fix.bootA)
    await bed.discoverAndStart()
    try #require(await bed.sync.sessions[Fix.own] == .own)
    for relay in [Fix.own, Fix.relayA] {
      bed.network.setReachable(relay, false)
      await bed.drop(relay)
    }
    let post = Self.post()
    try await bed.sync.publish(post)
    await bed.settle()
    #expect(await Self.item(post, in: bed)?.status == .waiting)
    await bed.sync.discard(post.id)
    for relay in [Fix.own, Fix.relayA] { bed.network.setReachable(relay, true) }
    await bed.advance(by: .minutes(5))
    try #require(await bed.state.relays[Fix.own]?.link == .open, "the relay never came back")
    #expect(!Self.holds(Fix.own, post, in: bed) && !Self.holds(Fix.relayA, post, in: bed))
  }

  /// Deleted before anything was sent: neither the post nor its deletion ever leaves the device.
  @Test func deletingAnUnsentPostDropsBoth() async throws {
    let bed = try Self.world()
    await Self.offline(bed)
    let post = Self.post()
    try await bed.sync.publish(post)
    await bed.settle()
    var batches = await bed.sync.storedEvents().makeAsyncIterator()
    let deletion = Self.deletion(of: post)
    try await bed.sync.publish(deletion)
    #expect(await batches.next() == [deletion], "the timelines remove the post")
    #expect(try bed.store.event(id: post.id) == nil && bed.store.event(id: deletion.id) == nil)
    await Self.online(bed)
    #expect(await bed.state.outbox.isEmpty)
    #expect(bed.network.relay(Fix.own)?.events.isEmpty == true)
  }

  /// One relay took the post, the other does not answer. The deletion goes to the first, and to the second when it is
  /// back; the post does not.
  @Test func deletingASentPostStopsItAndSendsTheDeletion() async throws {
    let bed = try Self.world()
    bed.network.setReachable(Fix.relayA, false)
    let post = Self.post()
    try await bed.sync.publish(post)
    await bed.settle()
    #expect(await Self.item(post, in: bed)?.status == .sent)
    let deletion = Self.deletion(of: post)
    try await bed.sync.publish(deletion)
    await bed.settle()
    #expect(Self.holds(Fix.own, deletion, in: bed))
    #expect(try bed.store.event(id: deletion.id) != nil)
    bed.network.setReachable(Fix.relayA, true)
    await bed.advance(by: .minutes(5))
    #expect(Self.holds(Fix.relayA, deletion, in: bed) && !Self.holds(Fix.relayA, post, in: bed))
    #expect(await bed.state.outbox.isEmpty)
  }

  /// The home sync holds three of four sockets, and a relay that never opens has the last one: the other relay waits
  /// for its turn, and the home sync keeps its sessions.
  @Test func aSendWaitsForASocketAndTakesNoneOfTheHomeSync() async throws {
    let bed = try SyncWorld.twoRelays(budget: 3) { $0.socketCap = 4 }
    let silent = RelayURL("wss://write-silent.example.com")
    let list = Self.person.sign(
      createdAt: Fix.now - 100, kind: 10_002,
      tags: [["r", silent.string, "read"], ["r", Fix.relayC.string, "read"]], content: "")
    _ = try bed.store.insert([try #require(VerifiedEvent(verifying: list))], from: nil)
    bed.network.setSilent(silent)
    bed.network.add(Fix.relay(Fix.relayC))
    await bed.discoverAndStart()
    let home = await bed.sync.sessions
    try #require(home.count == 3)
    let post = Self.post(to: [Self.person])
    try await bed.sync.publish(post)
    await bed.settle()
    #expect(await Set(bed.sync.sessions.keys) == Set(home.keys).union([silent]))
    #expect(!Self.holds(Fix.relayC, post, in: bed))
    await bed.advance(by: OutboxMachine.answerLimit)
    #expect(Self.holds(Fix.relayC, post, in: bed), "the turn never came")
    #expect(await Self.item(post, in: bed)?.status == .sent)
    #expect(await bed.sync.sessions.filter { home[$0.key] != nil } == home)
  }

  /// What the advice on the account's own list is made from (docs/spec.md, "Profile and relays"): refusals of the
  /// account's own posts, on how many days a relay was tried in vain, where the followed write, and which relays take
  /// anybody for nothing.
  @Test func whatIsKnownOfRelaysIsReadWithoutAskingAny() async throws {
    let author = Fix.authors[0]
    let bed = try SyncWorld.twoRelays(budget: 3)
    bed.network.add(
      Fix.relay(Fix.own) {
        $0.postLimit = FakePostLimit(saved: 0, more: 0, every: 1000, words: "blocked: members only")
      })
    var paid = RelayInformationDocument()
    paid.paymentRequired = true
    bed.fetcher.set(paid, for: Fix.relayA)
    for relay in [Fix.own, Fix.relayB, Fix.bootA] { bed.fetcher.set(RelayInformationDocument(), for: relay) }
    let gone = GoneRelays.Failure(since: Fix.now - 9 * 86_400, tried: Fix.now - 3600, days: 4)
    await bed.sync.save(GoneRelays(failures: [Fix.relayB: gone]))
    await bed.discoverAndStart()
    for (index, text) in ["one", "two", "three"].enumerated() {
      try await bed.sync.publish(Fix.account.sign(createdAt: Fix.now + Int64(index), kind: 1, content: text))
      await bed.settle()
    }
    // Somebody else's post it refuses, too, says nothing of the account's.
    let other = author.sign(createdAt: Fix.now, kind: 1, content: "theirs")
    _ = try bed.store.insert([try #require(VerifiedEvent(verifying: other))], from: nil)
    try await bed.sync.broadcast(other.id, to: [Fix.own])
    await bed.settle()

    let asked = bed.transport.actions.count
    let record = await bed.sync.relayRecord()
    #expect(record.refusals == [Fix.own: .init(posts: 3, words: "blocked: members only")])
    #expect(record.silent == [Fix.relayB: 4])
    #expect(record.writers.map(Set.init) == [[Fix.relayA, Fix.relayB]])
    #expect(record.offered.contains(Fix.bootA), "its page says that it takes anybody")
    #expect(record.offered.isDisjoint(with: [Fix.own, Fix.relayA, Fix.relayB, Fix.bootB]))
    #expect(BootstrapRelays.defaults.filter { !BootstrapRelays.isIndex($0) }.allSatisfy(record.offered.contains))
    #expect(!record.readsOwnRelays)
    #expect(bed.transport.actions.count == asked, "nobody was asked")
  }
}
