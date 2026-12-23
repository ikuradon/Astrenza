import AstrenzaCore
import NostrKit
import NostrTestSupport
import Testing

@testable import RelayCore

/// One AUTH round against stale and mismatched answers, its timeouts, the per-connection latch and context updates.
struct AuthRoundTests {
  static let relay = RelayURL("wss://auth-round.example")
  static let own = AuthContext(isOwnRelay: true, hasSigner: true)

  /// The request the machine is waiting on, if it is signing.
  static func pending(_ machine: AuthMachine) -> AuthRequest? {
    if case .signing(let request) = machine.phase { request } else { nil }
  }

  /// The pending request's challenge.
  static func signingChallenge(_ machine: AuthMachine) -> String? { pending(machine)?.template.challenge }

  /// The challenges of the sign commands.
  static func signs(_ commands: [AuthMachine.Command]) -> [String] {
    commands.compactMap { if case .sign(let request) = $0 { request.template.challenge } else { nil } }
  }

  /// An event signed for the template with some fields changed.
  static func forged(
    _ template: AuthTemplate, kind: Int = 22242, tags: [NostrKit.Tag]? = nil, content: String = "",
    createdAt: Int64? = nil
  ) -> Event {
    AuthTests.signer.sign(
      createdAt: createdAt ?? template.createdAt, kind: kind, tags: tags ?? template.tags, content: content)
  }

  /// Commands without the timeout bookkeeping.
  static func plain(_ commands: [AuthMachine.Command]) -> [AuthMachine.Command] {
    commands.filter { command in
      switch command {
      case .scheduleTimeout, .cancelTimeout: false
      default: true
      }
    }
  }

  static func signing(_ challenge: String, context: AuthContext = own) -> AuthMachine {
    var machine = AuthMachine(relay: relay, account: AuthTests.account, context: context)
    _ = machine.handle(.challenge(challenge), now: .zero)
    _ = machine.handle(.refused, now: .zero)
    return machine
  }

  @Test func aNewChallengeWhileSigningSignsAgainAndTheOldSignatureIsIgnored() throws {
    var machine = Self.signing("c1")
    let first = try #require(Self.pending(machine))
    #expect(Self.signs(machine.handle(.challenge("c2"), now: .zero)) == ["c2"])
    #expect(Self.plain(machine.handle(AuthTests.answer(first), now: .zero)).isEmpty)
    let second = try #require(Self.pending(machine))
    #expect(second.template.challenge == "c2" && second.attempt != first.attempt)
    let fresh = AuthTests.signed(second)
    #expect(Self.plain(machine.handle(.signed(second.attempt, fresh), now: .zero)) == [.send(.auth(fresh))])
    // The same challenge again is not a new round.
    var same = Self.signing("c1")
    #expect(Self.plain(same.handle(.challenge("c1"), now: .zero)).isEmpty)
  }

  @Test func aSignatureFromAnEarlierConnectionIsIgnored() throws {
    var machine = Self.signing("c1")
    let old = try #require(Self.pending(machine))
    _ = machine.handle(.disconnected, now: .zero)
    _ = machine.handle(.challenge("c2"), now: .zero)
    #expect(Self.signs(machine.handle(.refused, now: .zero)) == ["c2"])
    #expect(Self.plain(machine.handle(AuthTests.answer(old), now: .zero)).isEmpty)
    #expect(Self.plain(machine.handle(.signingFailed(old.attempt, "late"), now: .zero)).isEmpty)
    let current = try #require(Self.pending(machine))
    let fresh = AuthTests.signed(current)
    #expect(Self.plain(machine.handle(.signed(current.attempt, fresh), now: .zero)) == [.send(.auth(fresh))])
  }

  /// Gate probe: the same challenge value on a new connection must not match the earlier connection's attempt.
  @Test func aRepeatedChallengeOnANewConnectionNeverMatchesTheOldAttempt() throws {
    var machine = Self.signing("c1")
    let old = try #require(Self.pending(machine))
    let oldEvent = AuthTests.signed(old)
    _ = machine.handle(.disconnected, now: .zero)
    _ = machine.handle(.challenge("c1"), now: .zero)
    #expect(Self.signs(machine.handle(.refused, now: .zero)) == ["c1"])
    let current = try #require(Self.pending(machine))
    #expect(current.attempt.connection == old.attempt.connection + 1)
    // The earlier connection's signature and failure are ignored ...
    #expect(Self.plain(machine.handle(.signed(old.attempt, oldEvent), now: .zero)).isEmpty)
    #expect(Self.plain(machine.handle(.signingFailed(old.attempt, "old"), now: .zero)).isEmpty)
    #expect(machine.phase == .signing(current))
    // ... and only the current attempt's answer is sent.
    let fresh = AuthTests.signed(current)
    #expect(Self.plain(machine.handle(.signed(current.attempt, fresh), now: .zero)) == [.send(.auth(fresh))])
  }

  /// Gate probe: A, B, A on one connection; the first A's signature does not answer the second A.
  @Test func aChallengeThatComesBackIsANewAttempt() throws {
    var machine = Self.signing("A")
    let first = try #require(Self.pending(machine))
    _ = machine.handle(.challenge("B"), now: .zero)
    #expect(Self.signs(machine.handle(.challenge("A"), now: .zero)) == ["A"])
    let third = try #require(Self.pending(machine))
    #expect(third.attempt != first.attempt)
    #expect(Self.plain(machine.handle(AuthTests.answer(first), now: .zero)).isEmpty)
    #expect(Self.plain(machine.handle(.signingFailed(first.attempt, "old"), now: .zero)).isEmpty)
    #expect(machine.phase == .signing(third))
  }

  /// Gate probe: only an event that is exactly the pending template is sent.
  @Test func onlyAnEventThatIsExactlyThePendingTemplateIsSent() throws {
    var machine = Self.signing("c")
    let request = try #require(Self.pending(machine))
    let template = request.template
    let elsewhere: NostrKit.Tag = ["relay", "wss://elsewhere.example"]
    let forgeries = [
      Self.forged(template, kind: 1),
      Self.forged(template, tags: [elsewhere, ["challenge", "c"]]),
      Self.forged(template, tags: template.tags + [elsewhere]),
      Self.forged(template, tags: template.tags + [["challenge", "other"]]),
      Self.forged(template, tags: template.tags + [["p", "extra"]]),
      Self.forged(template, tags: [["relay", template.relay.string, "x"], ["challenge", "c"]]),
      Self.forged(template, tags: [["challenge", "c"]]),
      Self.forged(template, content: "altered"),
      Self.forged(template, createdAt: template.createdAt + 1),
    ]
    for forged in forgeries {
      #expect(Self.plain(machine.handle(.signed(request.attempt, forged), now: .zero)).isEmpty, "\(forged.tags)")
    }
    #expect(machine.phase == .signing(request))
    #expect(machine.authEventIDs.isEmpty)
    // Tag order does not matter.
    let reordered = Self.forged(template, tags: template.tags.reversed())
    #expect(Self.plain(machine.handle(.signed(request.attempt, reordered), now: .zero)) == [.send(.auth(reordered))])
  }

  @Test func theTemplateCarriesTheWallTimeOnTheMonotonicClock() throws {
    var machine = AuthMachine(relay: Self.relay, account: AuthTests.account, context: Self.own)
    _ = machine.handle(.challenge("c"), now: .seconds(10), unixTime: 1_700_000_000)
    let request = try #require(AuthTests.request(machine.handle(.refused, now: .seconds(25))))
    #expect(request.template.createdAt == 1_700_000_015)
  }

  @Test func signingHasItsOwnLongerTimeout() throws {
    var machine = AuthMachine(relay: Self.relay, account: AuthTests.account, context: Self.own)
    machine.signingTimeout = .seconds(300)
    _ = machine.handle(.challenge("c"), now: .zero)
    #expect(machine.handle(.refused, now: .seconds(1)).contains(.scheduleTimeout(at: .seconds(301))))
    let request = try #require(Self.pending(machine))
    #expect(machine.handle(AuthTests.answer(request), now: .seconds(40)).contains(.scheduleTimeout(at: .seconds(70))))
  }

  @Test func aFailedRoundIsNotRetriedOnTheSameConnection() throws {
    for failure in ["ok false", "timeout", "signer"] {
      var machine = Self.signing("c")
      let request = try #require(Self.pending(machine))
      switch failure {
      case "ok false":
        let event = AuthTests.signed(request)
        _ = machine.handle(.signed(request.attempt, event), now: .zero)
        _ = machine.handle(.ok(event.id, accepted: false, reason: RelayReason("invalid: no")), now: .zero)
      case "timeout": _ = machine.handle(.timeout, now: .seconds(500))
      default: _ = machine.handle(.signingFailed(request.attempt, "cancelled"), now: .zero)
      }
      // Only the relay's own no is final for what is sent next.
      #expect(
        Self.plain(machine.handle(.refused, now: .zero))
          == [.fail("AUTH failed on this connection", forNow: failure != "ok false")], "\(failure)")
      #expect(Self.plain(machine.handle(.challenge("c2"), now: .zero)).isEmpty, "\(failure)")
      _ = machine.handle(.disconnected, now: .zero)
      _ = machine.handle(.challenge("c3"), now: .zero)
      #expect(Self.signs(machine.handle(.refused, now: .zero)) == ["c3"], "\(failure)")
    }
  }

  /// A relay too busy to check an AUTH refused nobody: it stays a route, and a post waiting there is tried again.
  @Test func aRelayThatIsBusyFailsTheRoundOnlyForNow() throws {
    for reason in ["rate-limited: slow down", "error: database is away"] {
      var machine = Self.signing("c")
      let event = AuthTests.signed(try #require(Self.pending(machine)))
      _ = machine.handle(.signed(try #require(Self.pending(machine)).attempt, event), now: .zero)
      let commands = machine.handle(.ok(event.id, accepted: false, reason: RelayReason(reason)), now: .zero)
      #expect(Self.plain(commands) == [.fail("AUTH refused: \(reason)", forNow: true)])
    }
  }

  @Test func aRefusalAnsweredAfterTheAuthOKIsReplayedWithoutANewRound() throws {
    var machine = Self.signing("c")
    let request = try #require(Self.pending(machine))
    let event = AuthTests.signed(request)
    _ = machine.handle(.signed(request.attempt, event), now: .zero)
    _ = machine.handle(.ok(event.id, accepted: true, reason: RelayReason("")), now: .zero)
    // A REQ sent before the AUTH, refused only now: replayed (the request machine replays each message once).
    #expect(Self.plain(machine.handle(.refused, now: .zero)) == [.replay])
    #expect(machine.phase == .authenticated)
  }

  @Test func theContextCanChangeDuringTheSession() {
    // A relay dropped from the own list, with no remembered answer: the round in progress stops.
    var machine = Self.signing("c")
    let dropped = AuthContext(isOwnRelay: false, hasSigner: true)
    #expect(
      Self.plain(machine.handle(.updateContext(dropped), now: .zero))
        == AuthTests.refusal("AUTH no longer permitted", relay: Self.relay))
    #expect(machine.phase == .idle)
    let prompt = AuthTests.prompt(relay: Self.relay)
    #expect(Self.plain(machine.handle(.refused, now: .zero)) == [.askUser(prompt)])
    // An answer given elsewhere settles the open question: it is withdrawn and the round signs.
    let allowed = AuthContext(isOwnRelay: false, rememberedAnswer: .allow, hasSigner: true)
    let settled = Self.plain(machine.handle(.updateContext(allowed), now: .zero))
    #expect(settled.first == .withdrawPrompt(prompt) && Self.signs(settled) == ["c"])
    // A revoked answer: later refusals are not answered.
    var revoked = Self.signing("c", context: allowed)
    let denied = AuthContext(isOwnRelay: false, rememberedAnswer: .deny, hasSigner: true)
    _ = revoked.handle(.updateContext(denied), now: .zero)
    #expect(
      Self.plain(revoked.handle(.refused, now: .zero))
        == AuthTests.refusal("AUTH not permitted for this relay", relay: Self.relay))
    // A signer added to a read-only account.
    var readOnly = Self.signing("c", context: AuthContext(isOwnRelay: true, hasSigner: false))
    #expect(readOnly.phase == .cannotServe)
    _ = readOnly.handle(.updateContext(Self.own), now: .zero)
    #expect(Self.signs(readOnly.handle(.refused, now: .zero)) == ["c"])
  }

  /// Per relay and account, a second question is asked only after the first was answered or withdrawn, and an
  /// answer to a question from an earlier connection is only remembered (it never signs on a later connection).
  @Test func aSecondQuestionOnlyAfterTheFirstIsAnsweredOrWithdrawn() {
    let other = AuthContext(isOwnRelay: false, hasSigner: true)
    var machine = AuthMachine(relay: Self.relay, account: AuthTests.account, context: other)
    _ = machine.handle(.challenge("c1"), now: .zero)
    let first = AuthTests.prompt(relay: Self.relay)
    #expect(Self.plain(machine.handle(.refused, now: .zero)) == [.askUser(first)])
    #expect(Self.plain(machine.handle(.refused, now: .zero)).isEmpty, "one question at a time")
    // The connection drops with the question open: it stays open, but its answer would only be remembered.
    _ = machine.handle(.disconnected, now: .zero)
    #expect(machine.prompt == first)
    // The relay becomes an own relay: the open question no longer applies and is withdrawn; the next refusal signs.
    #expect(Self.plain(machine.handle(.updateContext(Self.own), now: .zero)) == [.withdrawPrompt(first)])
    _ = machine.handle(.challenge("c2"), now: .zero)
    #expect(Self.signs(machine.handle(.refused, now: .zero)) == ["c2"])
    #expect(
      Self.plain(machine.handle(.updateContext(other), now: .zero))
        == AuthTests.refusal("AUTH no longer permitted", relay: Self.relay))
    // The first question was withdrawn, so this connection may ask its own.
    let second = AuthTests.prompt(1, number: 2, relay: Self.relay)
    #expect(Self.plain(machine.handle(.refused, now: .zero)) == [.askUser(second)])
    // A late answer to the withdrawn question is only remembered; the open one is answered for real.
    #expect(
      Self.plain(machine.handle(.userAnswered(first, .allow), now: .zero)) == [.rememberAnswer(Self.relay, .allow)])
    #expect(machine.phase == .askingUser)
    let answer = Self.plain(machine.handle(.userAnswered(second, .allow), now: .zero))
    #expect(answer.first == .rememberAnswer(Self.relay, .allow) && Self.signs(answer) == ["c2"])
  }

  /// Gate probe (A4): the question from an earlier connection is withdrawn before the new connection asks, and its
  /// answer never signs on the new connection.
  @Test func anAnswerToAQuestionFromAnEarlierConnectionNeverSigns() {
    var machine = AuthMachine(
      relay: Self.relay, account: AuthTests.account, context: AuthContext(isOwnRelay: false, hasSigner: true))
    _ = machine.handle(.challenge("c1"), now: .zero)
    let first = AuthTests.prompt(relay: Self.relay)
    _ = machine.handle(.refused, now: .zero)
    _ = machine.handle(.disconnected, now: .zero)
    _ = machine.handle(.challenge("c2"), now: .zero)
    let second = AuthTests.prompt(1, number: 2, relay: Self.relay)
    #expect(Self.plain(machine.handle(.refused, now: .zero)) == [.withdrawPrompt(first), .askUser(second)])
    #expect(
      Self.plain(machine.handle(.userAnswered(first, .allow), now: .zero)) == [.rememberAnswer(Self.relay, .allow)])
    #expect(machine.phase == .askingUser && machine.prompt == second)
    // With no refusal on the new connection, the old answer only remembers.
    var quiet = AuthMachine(
      relay: Self.relay, account: AuthTests.account, context: AuthContext(isOwnRelay: false, hasSigner: true))
    _ = quiet.handle(.challenge("c1"), now: .zero)
    _ = quiet.handle(.refused, now: .zero)
    _ = quiet.handle(.disconnected, now: .zero)
    _ = quiet.handle(.challenge("c2"), now: .zero)
    #expect(Self.plain(quiet.handle(.userAnswered(first, .allow), now: .zero)) == [.rememberAnswer(Self.relay, .allow)])
    #expect(quiet.phase == .idle && quiet.prompt == nil)
  }

  @Test func aQuestionCarriesTheAccount() {
    let account = AuthTests.signer.publicKey
    var machine = AuthMachine(
      relay: Self.relay, account: account, context: AuthContext(isOwnRelay: false, hasSigner: true))
    #expect(
      Self.plain(machine.handle(.refused, now: .zero)) == [
        .askUser(AuthPrompt(relay: Self.relay, account: account, connection: 0, number: 1))
      ])
  }
}
