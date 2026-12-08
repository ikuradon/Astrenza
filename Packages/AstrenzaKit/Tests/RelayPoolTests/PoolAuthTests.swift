import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPoolTestSupport
import Testing

@testable import RelayPool

/// AUTH routing in the shell (decision 0002: R13, S3, S3a and the M2b-3 shell lines), on the fake transport with the
/// test signer only.
@Suite(.timeLimit(.minutes(1)))
struct PoolAuthTests {
  typealias Fixtures = PoolFixtures
  static let challenge = "synthetic-challenge-1"
  static let refusal = RelayReason("auth-required: we only serve authenticated users")

  static func authEvents(_ bed: PoolTestBed, connection: Int? = nil) -> [Event] {
    bed.transport.actions.compactMap { action -> Event? in
      guard case .send(let index, let text) = action, connection == nil || index == connection,
        case .auth(let event) = try? ClientMessage(json: Array(text.utf8))
      else { return nil }
      return event
    }
  }

  static func questions(_ bed: PoolTestBed) async -> [AuthQuestion] {
    await bed.events.compactMap { if case .authQuestion(let question) = $0 { question } else { nil } }
  }

  static func withdrawn(_ bed: PoolTestBed) async -> [AuthQuestionID] {
    await bed.events.compactMap { if case .authQuestionWithdrawn(let id) = $0 { id } else { nil } }
  }

  /// Opens a session, lets the socket open, sends the challenge and one stream the relay refuses with auth-required.
  /// With a gated signer, `settle` must be false: `drain()` would wait for the held signature.
  static func refused(_ bed: PoolTestBed, _ relay: RelayURL, role: RelayRole, settle: Bool = true) async -> SessionKey {
    func settled() async {
      if settle {
        await bed.pool.drain()
      } else {
        await bed.pool.pipeline.waitUntilIdle()
      }
    }
    let key = await bed.pool.openSession(relay: relay, account: Fixtures.account.publicKey, role: role)
    await bed.pool.submit(Fixtures.stream("home"), to: key)
    await settled()
    let socket = bed.transport.latest
    await socket?.deliver(.opened)
    await socket?.deliver(text: Fixtures.frame(.auth(challenge: challenge)))
    let id = bed.reqIDs.last ?? ""
    await socket?.deliver(text: Fixtures.frame(.closed(subscriptionID: id, reason: refusal)))
    await settled()
    return key
  }

  @Test func aReadOnlyAccountNeverSignsNorAsks() async {
    let bed = PoolTestBed()
    let key = await Self.refused(bed, Fixtures.relayA, role: .outbox)
    #expect(await bed.pool.slots[key]?.session.auth.context.hasSigner == false)
    #expect(Self.authEvents(bed).isEmpty)
    #expect(await Self.questions(bed).isEmpty)
    #expect(await bed.events.contains(.routeCannotServe(key, reason: "AUTH required without a signer")))
    #expect(await bed.finished("home") == RequestOutcome(ends: [.refused("AUTH needs a signer")]))
  }

  /// R13 with the test signer: an own relay authenticates without asking; the event is signed by the session's
  /// account with `created_at` from the wall time passed with the input (here after the wall clock jumped).
  @Test func anOwnRelayAuthenticatesWithTheSessionsAccountAndReplays() async throws {
    let bed = PoolTestBed()
    await bed.pool.attachSigner(TestAuthSigner(Fixtures.account))
    bed.wall.jump(by: .hours(1))
    let key = await Self.refused(bed, Fixtures.relayA, role: .own)
    let auth = try #require(Self.authEvents(bed).first)
    #expect(auth.pubkey == Fixtures.account.publicKey)
    #expect(auth.kind == 22242)
    #expect(auth.createdAt == bed.wall.unixSeconds)
    #expect(auth.tags.contains(["challenge", Self.challenge]))
    #expect(auth.tags.contains(["relay", Fixtures.relayA.string]))
    #expect(await Self.questions(bed).isEmpty)
    await bed.relay(Fixtures.frame(.ok(eventID: auth.id, accepted: true, reason: RelayReason(""))))
    #expect(await bed.events.contains(.authenticated(key)))
    #expect(bed.reqIDs == ["rc-s1", "rc-s1"], "the refused stream is replayed once")
  }

  /// S3a: one question per prompt identity; the answer carries the exact prompt; a second answer is dropped.
  @Test func oneQuestionPerPromptAndItsAnswerGoesBackOnce() async throws {
    let bed = PoolTestBed()
    await bed.pool.attachSigner(TestAuthSigner(Fixtures.account))
    let key = await Self.refused(bed, Fixtures.relayA, role: .outbox)
    await bed.pool.submit(Fixtures.fetch("more", Filter(kinds: [7])), to: key)
    await bed.pool.drain()
    await bed.relay(Fixtures.frame(.closed(subscriptionID: bed.reqIDs.last ?? "", reason: Self.refusal)))
    let questions = await Self.questions(bed)
    #expect(questions.count == 1)
    let question = try #require(questions.first)
    #expect(question.relay == Fixtures.relayA)
    #expect(question.account == Fixtures.account.publicKey)
    #expect(Self.authEvents(bed).isEmpty, "nothing is signed before the answer")
    #expect(await bed.pool.answerAuth(question.id, .allow))
    await bed.pool.drain()
    #expect(Self.authEvents(bed).count == 1)
    #expect(await bed.events.contains(.authAnswerRemembered(key, .allow)))
    #expect(await bed.pool.answerAuth(question.id, .deny) == false)
    await bed.pool.drain()
    #expect(await bed.events.contains(.dropped(.answerWithoutQuestion(question.id))))
    #expect(await bed.pool.openAuthQuestions.isEmpty)
  }

  /// A question asked on an earlier connection is withdrawn when a later connection asks; the shell removes it and
  /// drops a late answer to it, so it can never be taken for the newer question.
  @Test func aWithdrawnQuestionIsRemovedAndALateAnswerToItIsDropped() async throws {
    let bed = PoolTestBed()
    await bed.pool.attachSigner(TestAuthSigner(Fixtures.account))
    _ = await Self.refused(bed, Fixtures.relayA, role: .outbox)
    let first = try #require(await Self.questions(bed).first)
    // The connection drops; the stream is sent again on the next one and refused again.
    await bed.relay(.closed(code: 1006))
    await bed.advance(by: .seconds(2))
    await bed.relay(.opened)
    await bed.relay(Fixtures.frame(.auth(challenge: "synthetic-challenge-2")))
    await bed.relay(Fixtures.frame(.closed(subscriptionID: bed.reqIDs.last ?? "", reason: Self.refusal)))
    #expect(await Self.withdrawn(bed) == [first.id])
    let questions = await Self.questions(bed)
    #expect(questions.count == 2)
    let second = try #require(questions.last)
    #expect(second.id != first.id)
    #expect(await bed.pool.openAuthQuestions == [second])
    #expect(await bed.pool.answerAuth(first.id, .allow) == false)
    await bed.pool.drain()
    #expect(Self.authEvents(bed).isEmpty, "a withdrawn question's answer signs nothing")
    #expect(await bed.pool.answerAuth(second.id, .allow))
    await bed.pool.drain()
    let auth = try #require(Self.authEvents(bed).first)
    #expect(auth.tags.contains(["challenge", "synthetic-challenge-2"]))
  }

  /// Signer results go back to the session that asked: two relays sign at once and the results come back in the
  /// other order; each AUTH goes out on its own relay's socket with its own relay tag.
  @Test func signerResultsGoBackToTheSessionThatAsked() async throws {
    let bed = PoolTestBed()
    let signer = GatedAuthSigner(Fixtures.account)
    await bed.pool.attachSigner(signer)
    _ = await Self.refused(bed, Fixtures.relayA, role: .own, settle: false)
    _ = await Self.refused(bed, Fixtures.relayB, role: .own, settle: false)
    await signer.waitForRequests(2)
    #expect(Set(signer.templates.map(\.relay)) == [Fixtures.relayA, Fixtures.relayB])
    signer.releaseAllNewestFirst()
    await bed.pool.drain()
    let onA = Self.authEvents(bed, connection: 0)
    let onB = Self.authEvents(bed, connection: 1)
    #expect(onA.count == 1)
    #expect(onB.count == 1)
    #expect(onA.first?.tags.contains(["relay", Fixtures.relayA.string]) == true)
    #expect(onB.first?.tags.contains(["relay", Fixtures.relayB.string]) == true)
  }

  @Test func aSignerResultForAClosedSessionIsDropped() async {
    let bed = PoolTestBed()
    let signer = GatedAuthSigner(Fixtures.account)
    await bed.pool.attachSigner(signer)
    let key = await Self.refused(bed, Fixtures.relayA, role: .own, settle: false)
    await signer.waitForRequests(1)
    await bed.pool.closeSession(key)
    // The same relay and account again: a new session, which must not take the old result.
    _ = await bed.pool.openSession(relay: Fixtures.relayA, account: Fixtures.account.publicKey, role: .own)
    signer.releaseAllNewestFirst()
    await bed.pool.drain()
    await bed.relay(.opened)
    #expect(await bed.events.contains(.dropped(.signerResultWithoutSession(key))))
    #expect(Self.authEvents(bed).isEmpty)
  }

  @Test func aSignerResultFromADetachedSignerIsDropped() async {
    let bed = PoolTestBed()
    let signer = GatedAuthSigner(Fixtures.account)
    await bed.pool.attachSigner(signer)
    let key = await Self.refused(bed, Fixtures.relayA, role: .own, settle: false)
    await signer.waitForRequests(1)
    await bed.pool.detachSigner(account: Fixtures.account.publicKey)
    await bed.pool.attachSigner(TestAuthSigner(Fixtures.account))
    signer.releaseAllNewestFirst()
    await bed.pool.drain()
    #expect(await bed.events.contains(.dropped(.signerResultFromReplacedSigner(key))))
    #expect(Self.authEvents(bed).isEmpty)
  }

  /// A result that comes back after the socket was replaced is for an attempt of the old connection: the machine
  /// ignores it and nothing goes out on the new socket.
  @Test func aSignatureForAnEarlierConnectionIsNeverSent() async {
    let bed = PoolTestBed()
    let signer = GatedAuthSigner(Fixtures.account)
    await bed.pool.attachSigner(signer)
    _ = await Self.refused(bed, Fixtures.relayA, role: .own, settle: false)
    await signer.waitForRequests(1)
    await bed.transport.latest?.deliver(.closed(code: 1006))
    signer.releaseAllNewestFirst()
    await bed.pool.drain()
    await bed.advance(by: .seconds(2))
    await bed.relay(.opened)
    #expect(Self.authEvents(bed).isEmpty)
  }

  @Test func anEventSignedByAnotherKeyIsASigningFailure() async {
    let bed = PoolTestBed()
    let other = TestSigner(label: "pool-other-account")
    await bed.pool.attachSigner(TestAuthSigner(Fixtures.account, signingKey: other))
    _ = await Self.refused(bed, Fixtures.relayA, role: .own)
    #expect(Self.authEvents(bed).isEmpty)
    #expect(await bed.finished("home") == RequestOutcome(ends: [.refused("signing failed: signed by another key")]))
  }

  /// The M2b-3 gate's G2: the right template under the session account's pubkey and id, but a signature by another
  /// key. The shell verifies the event before the session sees it: a signing failure, and no AUTH is sent.
  @Test func anEventClaimingTheAccountWithAnotherKeysSignatureIsASigningFailure() async {
    let bed = PoolTestBed()
    let other = TestSigner(label: "pool-other-account")
    await bed.pool.attachSigner(TestAuthSigner(Fixtures.account, signatureKey: other))
    _ = await Self.refused(bed, Fixtures.relayA, role: .own)
    #expect(Self.authEvents(bed).isEmpty)
    #expect(
      await bed.finished("home")
        == RequestOutcome(ends: [.refused("signing failed: the signed event does not verify (invalidSignature)")]))
  }

  @Test func detachingTheSignerWithdrawsTheOpenQuestion() async throws {
    let bed = PoolTestBed()
    await bed.pool.attachSigner(TestAuthSigner(Fixtures.account))
    let key = await Self.refused(bed, Fixtures.relayA, role: .outbox)
    let question = try #require(await Self.questions(bed).first)
    await bed.pool.detachSigner(account: Fixtures.account.publicKey)
    await bed.pool.drain()
    #expect(await Self.withdrawn(bed) == [question.id])
    #expect(await bed.events.contains(.routeCannotServe(key, reason: "AUTH required without a signer")))
    #expect(await bed.pool.answerAuth(question.id, .allow) == false)
  }

  @Test func closingASessionWithdrawsItsQuestion() async throws {
    let bed = PoolTestBed()
    await bed.pool.attachSigner(TestAuthSigner(Fixtures.account))
    let key = await Self.refused(bed, Fixtures.relayA, role: .outbox)
    let question = try #require(await Self.questions(bed).first)
    await bed.pool.closeSession(key)
    await bed.pool.drain()
    #expect(await Self.withdrawn(bed) == [question.id])
    #expect(await bed.pool.answerAuth(question.id, .allow) == false)
  }
}
