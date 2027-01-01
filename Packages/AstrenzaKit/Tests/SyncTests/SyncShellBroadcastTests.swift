import FakeRelay
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import Store
import StoreCore
import SyncCore
import Synchronization
import Testing

@testable import Sync

/// Where a post got to, asking the relays for it, and sending it on (docs/spec.md, "How a post went out").
@Suite(.serialized, .hangCap)
struct SyncShellBroadcastTests {
  typealias Fix = SyncFixtures
  typealias Outbox = SyncShellOutboxTests

  static let author = Fix.authors[2]
  static let picked = RelayURL("wss://picked.example.com")

  static func theirs(_ tags: [NostrKit.Tag] = [], kind: Int = 1) -> Event {
    author.sign(createdAt: Fix.now - 60, kind: kind, tags: tags, content: "somebody else's")
  }

  /// `Outbox.world` with these posts stored and one more relay, which nothing names.
  static func world(
    _ posts: [Event] = [], store: GRDBStore? = nil, own: (inout FakeRelayConfig) -> Void = { _ in },
    adjust: (inout SyncSettings) -> Void = { _ in }
  ) throws -> SyncTestBed {
    let bed = try Outbox.world(store: store, own: own, adjust: adjust)
    bed.network.add(Fix.relay(picked))
    _ = try bed.store.insert(posts.map { try #require(VerifiedEvent(verifying: $0)) }, from: nil)
    return bed
  }

  static func progress(_ relays: [OutboxRelay]?) -> [RelayURL: OutboxRelay.Progress] {
    Dictionary((relays ?? []).map { ($0.relay, $0.progress) }) { first, _ in first }
  }

  /// Which relays took a post and what the others said is known when all is done, and after a relaunch. A reaction's is
  /// not kept.
  @Test func whatCameOfAPostIsKept() async throws {
    let bed = try Self.world(own: { $0.authRequiredForWrites = true })
    let post = Outbox.post()
    let reaction = Fix.account.sign(createdAt: Fix.now, kind: 7, tags: [["e", post.id.hex]], content: "+")
    for event in [post, reaction] { try await bed.sync.publish(event) }
    await bed.settle()
    #expect(await bed.state.outbox.isEmpty)
    let kept = await bed.state.deliveries
    #expect(Self.progress(kept[post.id]?.relays) == [Fix.own: .refused, Fix.relayA: .taken])
    #expect(kept[post.id]?.relays.first?.reason?.hasPrefix("auth-required:") == true)
    #expect(kept[reaction.id] == nil)
    await bed.sync.stop()
    let next = try Self.world(store: bed.store)
    await next.sync.launch()
    await next.settle()
    #expect(await next.state.deliveries == kept)
  }

  /// Somebody else's post, on an account that cannot sign: the picked relay gets the very JSON, also when the app was
  /// closed before it could. No other relay gets it, though the launch gives what no relay took the account's relays.
  @Test func aBroadcastSendsTheStoredPostToThePickedRelaysOnly() async throws {
    let signed = Self.theirs()
    let json = try #require(String(bytes: signed.rawJSON, encoding: .utf8)).replacing(
      "\"kind\":1", with: "\"kind\" : 1")
    let post = try Event(json: Array(json.utf8))
    let first = try Self.world([post])
    await Outbox.offline(first)
    try await first.sync.broadcast(post.id, to: [Self.picked])
    await first.settle()
    #expect(await Outbox.item(post, in: first)?.isUnderWay == true)
    await first.sync.stop()

    let bed = try Self.world(store: first.store)
    await bed.sync.launch()
    await bed.settle()
    let sent = bed.transport.actions.compactMap { if case .send(_, let text) = $0 { text } else { nil } }
    #expect(sent.contains("[\"EVENT\",\(json)]"))
    #expect(Outbox.holds(Self.picked, post, in: bed))
    #expect(!Outbox.holds(Fix.own, post, in: bed) && !Outbox.holds(Fix.relayA, post, in: bed))
    #expect(await bed.state.outbox.isEmpty)
    #expect(Self.progress(await bed.state.deliveries[post.id]?.relays) == [Self.picked: .taken])
  }

  /// A protected post of somebody else's (NIP-70), a message, one that is not here, and relays nothing is sent to. One of
  /// the account's own goes to its write relays, and nowhere else.
  @Test func whatMayNotBeSentOnIsRefused() async throws {
    let protected = Self.theirs([["-"]])
    let message = Self.theirs([["p", Fix.account.publicKey.hex]], kind: 4)
    let ownProtected = Fix.account.sign(createdAt: Fix.now, kind: 1, tags: [["-"]], content: "my own")
    let bed = try Self.world([protected, message, ownProtected])
    for event in [protected, message] {
      await #expect(throws: PublishError.notForBroadcast) {
        try await bed.sync.broadcast(event.id, to: [Self.picked])
      }
    }
    await #expect(throws: PublishError.notHere) { try await bed.sync.broadcast(Self.theirs().id, to: [Self.picked]) }
    await #expect(throws: PublishError.noRelay) {
      try await bed.sync.broadcast(ownProtected.id, to: [Outbox.index, RelayURL("wss" + "://localhost")])
    }
    await #expect(throws: PublishError.noRelay) { try await bed.sync.broadcast(ownProtected.id, to: [Self.picked]) }
    try await bed.sync.broadcast(ownProtected.id, to: [Self.picked, Fix.own])
    await bed.settle()
    #expect(Outbox.holds(Fix.own, ownProtected, in: bed) && !Outbox.holds(Self.picked, ownProtected, in: bed))
  }

  /// A post its author gave an end (NIP-40) goes to no further relay after it, although a list still shows it; and a relay
  /// that sends it again brings it to no timeline.
  @Test func aPostPastItsEndIsNotSentOn() async throws {
    let post = Self.theirs([["expiration", "\(Fix.now + 60)"]])
    let time = Mutex(Fix.now)
    let bed = try Self.world([post], store: try GRDBStore(now: { time.withLock(\.self) }))
    await bed.advance(by: .seconds(61))
    time.withLock { $0 += 61 }
    await #expect(throws: PublishError.ended) { try await bed.sync.broadcast(post.id, to: [Self.picked]) }
    #expect(bed.network.relay(Self.picked)?.events.isEmpty == true)

    let writer = StoreWriter(store: bed.store)
    var batches = await writer.storedEvents(seenOn: [Self.picked]).makeAsyncIterator()
    let next = Self.theirs([["t", "next"]])
    for event in [post, next] {
      await writer.storeForTest([try #require(VerifiedEvent(verifying: event))], from: Self.picked)
    }
    #expect(await batches.next() == [next])
  }

  /// It took the post once, so it counts as having it, and has it no longer. The page hears that it is on its way there
  /// before the call returns.
  @Test func aRelayThatLostThePostGetsItAgain() async throws {
    let bed = try Self.world()
    let post = Outbox.post()
    try await bed.sync.publish(post)
    await bed.settle()
    await bed.advancePastIdle()
    bed.network.add(Fix.relay(Fix.own))
    try await bed.sync.broadcast(post.id, to: [Fix.own])
    #expect(Self.progress(await Outbox.item(post, in: bed)?.relays) == [Fix.own: .waiting, Fix.relayA: .taken])
    await bed.settle()
    #expect(Outbox.holds(Fix.own, post, in: bed))
    #expect(Self.progress(await bed.state.deliveries[post.id]?.relays) == [Fix.own: .taken, Fix.relayA: .taken])
  }

  /// An own post that is out already, on its way to one more relay that does not answer: deleting it must not count as
  /// taking back what nobody has, and asks every relay that took it.
  @Test func deletingAPostThatIsSentOnReachesEveryRelayThatTookIt() async throws {
    let bed = try Self.world()
    let post = Outbox.post()
    try await bed.sync.publish(post)
    await bed.settle()
    try await bed.sync.broadcast(post.id, to: [Self.picked])
    await bed.settle()
    #expect(Self.progress(await bed.state.deliveries[post.id]?.relays).values.count { $0 == .taken } == 3)
    await Outbox.offline(bed)
    try await bed.sync.broadcast(post.id, to: [Fix.relayC])
    let deletion = Outbox.deletion(of: post)
    try await bed.sync.publish(deletion)
    await Outbox.online(bed)
    for relay in [Fix.own, Fix.relayA, Self.picked] { #expect(Outbox.holds(relay, deletion, in: bed), "\(relay)") }
    #expect(!Outbox.holds(Fix.relayC, post, in: bed))
  }

  /// Its author deletes a post while it waits to be sent on: it stays here.
  @Test func aPostItsAuthorDeletedIsNotSentOn() async throws {
    let post = Self.theirs()
    let deletion = Self.author.sign(createdAt: Fix.now, kind: 5, tags: [["e", post.id.hex]], content: "")
    let forged = Fix.authors[3].sign(createdAt: Fix.now, kind: 5, tags: [["e", post.id.hex]], content: "")
    let bed = try Self.world([post])
    await Outbox.offline(bed)
    try await bed.sync.broadcast(post.id, to: [Self.picked])
    await bed.settle()
    await bed.sync.outboxReceived([forged])
    #expect(await Outbox.item(post, in: bed) != nil, "somebody else asked")
    await bed.sync.outboxReceived([deletion])
    await Outbox.online(bed)
    #expect(!Outbox.holds(Self.picked, post, in: bed))
  }

  /// The store keeps what was deleted, and a page of its relays may still be open.
  @Test func aPostThatWasDeletedBeforeIsNotSentOn() async throws {
    let (theirs, own) = (Self.theirs(), Outbox.post())
    let forged = Fix.authors[3].sign(createdAt: Fix.now, kind: 5, tags: [["e", theirs.id.hex]], content: "")
    let bed = try Self.world([theirs, forged])
    try await bed.sync.broadcast(theirs.id, to: [Fix.relayC])
    try await bed.sync.publish(own)
    await bed.settle()
    #expect(Outbox.holds(Fix.relayC, theirs, in: bed), "somebody else asked")
    let deletion = Self.author.sign(createdAt: Fix.now, kind: 5, tags: [["e", theirs.id.hex]], content: "")
    _ = try bed.store.insert([try #require(VerifiedEvent(verifying: deletion))], from: nil)
    try await bed.sync.publish(Outbox.deletion(of: own))
    await bed.settle()
    for post in [theirs, own] {
      await #expect(throws: PublishError.deleted) { try await bed.sync.broadcast(post.id, to: [Self.picked]) }
    }
    await bed.settle()
    #expect(bed.network.relay(Self.picked)?.events.isEmpty == true)
  }

  /// One relay has the post, though it never said so when it was sent, one does not, and one says nothing.
  @Test func checkingAsksEachRelayForThePost() async throws {
    let bed = try Self.world(own: { $0.authRequiredForWrites = true })
    let post = Outbox.post()
    try await bed.sync.publish(post)
    await bed.settle()
    bed.network.store([post], on: Fix.own)
    bed.network.state.withLock { $0.relays[Fix.relayC]?.config.neverAnswer = true }
    let relays = [Fix.own, Fix.relayA, Self.picked, Fix.relayC]
    let asked = relays.map { relay in Task { await bed.sync.check(post.id, on: relay) } }
    _ = await spin(until: { await bed.sync.outboxWork.checks.open.count == relays.count })
    await bed.settle()
    await bed.advance(by: PostChecks.deadline)
    for (task, answer) in zip(asked, [PostCheck.has, .has, .lacks, .silent]) { #expect(await task.value == answer) }
    #expect(Self.progress(await bed.state.deliveries[post.id]?.relays) == [Fix.own: .taken, Fix.relayA: .taken])
    #expect(try bed.store.deliveries(account: Fix.account.publicKey) == [await bed.state.deliveries[post.id]])
    await bed.advancePastIdle()
    #expect(await bed.sync.sessions.isEmpty, "a temporary session stayed open")
  }

  /// "My relays only": nobody else is asked whether they have it.
  @Test func checkingKeepsToTheOwnRelaysWhereTheUserWantsThat() async throws {
    let post = Self.theirs()
    let bed = try Self.world([post], adjust: { $0.mode = .ownRelays })
    #expect(await bed.sync.check(post.id, on: Self.picked) == nil)
    let asked = Task { await bed.sync.check(post.id, on: Fix.own) }
    _ = await spin(until: { await bed.sync.outboxWork.checks.open.count == 1 })
    await bed.settle()
    #expect(await asked.value == .lacks)
    #expect(!SyncShellSendOutboxTests.opened(bed).contains(Self.picked))
  }
}
