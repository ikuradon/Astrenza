import NostrKit
import NostrTestSupport
import RelayCore
import RelayPoolTestSupport
import Testing

@testable import RelayPool

/// Late answers, the account's own relays, a changed signer and an event over a relay that wants AUTH.
extension PoolAuthTests {
  /// The tap and the close cross: the answer is remembered, and a session opened again starts with it.
  @Test(arguments: [AuthAnswer.allow, .deny])
  func theAnswerToAClosedSessionsQuestionIsRemembered(_ answer: AuthAnswer) async throws {
    let bed = PoolTestBed()
    await bed.pool.setSigner(TestAuthSigner(Fixtures.account), for: Fixtures.account.publicKey)
    let key = await Self.refused(bed, Fixtures.relayA, role: .outbox)
    let question = try #require(await Self.questions(bed).first)
    await bed.pool.closeSession(key)
    await bed.pool.drain()
    #expect(await Self.withdrawn(bed) == [question.id])
    #expect(await bed.pool.answerAuth(question.id, answer))
    await bed.pool.drain()
    #expect(await bed.events.contains(.authAnswerRemembered(key, answer)))
    // The caller read its saved answers before this one was saved.
    _ = await Self.refused(bed, Fixtures.relayA, role: .outbox)
    #expect(await Self.questions(bed).count == 1, "asked once")
    #expect(Self.authEvents(bed).count == (answer == .allow ? 1 : 0))
  }

  /// A no to the question of a closed session also ends the round of the session opened since.
  @Test func aLateNoReachesALaterSessionOfTheRelay() async throws {
    let bed = PoolTestBed()
    let signer = GatedAuthSigner(Fixtures.account)
    await bed.pool.setSigner(signer, for: Fixtures.account.publicKey)
    let key = await Self.refused(bed, Fixtures.relayA, role: .outbox)
    let question = try #require(await Self.questions(bed).first)
    await bed.pool.closeSession(key)
    await bed.pool.setOwnRelays([Fixtures.relayA], for: Fixtures.account.publicKey)
    _ = await Self.refused(bed, Fixtures.relayA, role: .outbox, settle: false)
    await signer.waitForRequests(1)
    await bed.pool.answerAuth(question.id, .deny)
    signer.releaseAllNewestFirst()
    await bed.pool.drain()
    #expect(Self.authEvents(bed).isEmpty)
  }

  /// R13: an own relay authenticates without a question whatever its session's role, also when the account's relay list
  /// arrives while the question is open; a relay that is no longer one asks.
  @Test func theOwnRelaysDecideWhoIsAskedNotTheRole() async throws {
    let bed = PoolTestBed()
    let account = Fixtures.account.publicKey
    await bed.pool.setSigner(TestAuthSigner(Fixtures.account), for: account)
    _ = await Self.refused(bed, Fixtures.relayA, role: .outbox)
    let question = try #require(await Self.questions(bed).first)
    await bed.pool.setOwnRelays([Fixtures.relayA, Fixtures.relayB], for: account)
    await bed.pool.drain()
    #expect(await Self.withdrawn(bed) == [question.id])
    #expect(Self.authEvents(bed, connection: 0).count == 1)
    _ = await Self.refused(bed, Fixtures.relayB, role: .discovery)
    #expect(Self.authEvents(bed, connection: 1).count == 1)
    _ = await Self.refused(bed, Fixtures.relayC, role: .own)
    #expect(Self.authEvents(bed, connection: 2).isEmpty)
    #expect(await Self.questions(bed).map(\.relay) == [Fixtures.relayA, Fixtures.relayC])
  }

  @Test func aSignerThatTakesAnothersPlaceSignsAtOnce() async {
    let bed = PoolTestBed()
    let account = Fixtures.account.publicKey
    let old = GatedAuthSigner(Fixtures.account)
    await bed.pool.setSigner(old, for: account)
    let key = await Self.refused(bed, Fixtures.relayA, role: .own, settle: false)
    await old.waitForRequests(1)
    await bed.pool.setSigner(TestAuthSigner(Fixtures.account), for: account)
    while Self.authEvents(bed).isEmpty, !Task.isCancelled { await Task.yield() }
    old.releaseAllNewestFirst()
    await bed.pool.drain()
    #expect(Self.authEvents(bed).count == 1, "only the new signer's event is sent")
    #expect(await bed.events.contains(.dropped(.signerResultFromReplacedSigner(key))))
  }

  @Test func aSignerOfAnotherAccountCountsAsNone() async {
    let bed = PoolTestBed()
    await bed.pool.setSigner(TestAuthSigner(TestSigner(label: "pool-other-account")), for: Fixtures.account.publicKey)
    let key = await Self.refused(bed, Fixtures.relayA, role: .own)
    #expect(Self.authEvents(bed).isEmpty)
    #expect(await bed.events.contains(.routeCannotServe(key, reason: "AUTH required without a signer")))
  }

  /// An event over a relay that wants AUTH: held, signed for, sent again and answered.
  @Test func anEventGoesOutAfterTheAuthItNeeds() async throws {
    let bed = PoolTestBed()
    let account = Fixtures.account.publicKey
    await bed.pool.setSigner(TestAuthSigner(Fixtures.account), for: account)
    let key = await bed.pool.openSession(relay: Fixtures.relayA, account: account, role: .own)
    let post = Fixtures.account.sign(createdAt: 1_700_000_200, kind: 1, content: "synthetic post")
    #expect(await bed.pool.publish(post, to: key))
    await bed.relay(.opened)
    await bed.relay(Fixtures.frame(.auth(challenge: Self.challenge)))
    await bed.relay(Fixtures.frame(.ok(eventID: post.id, accepted: false, reason: Self.refusal)))
    let auth = try #require(Self.authEvents(bed).first)
    await bed.relay(Fixtures.frame(.ok(eventID: auth.id, accepted: true, reason: RelayReason(""))))
    await bed.relay(Fixtures.frame(.ok(eventID: post.id, accepted: true, reason: RelayReason(""))))
    #expect(bed.sent.filter { $0 == .event(post) }.count == 2)
    #expect(await bed.events.contains(.published(key, post.id, accepted: true, reason: RelayReason(""))))
  }
}
