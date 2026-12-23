import AstrenzaCore
import NostrKit
import NostrTestSupport
import Testing

@testable import RelayCore

/// What may be signed and sent with a real signer (decision 0002, "M3 entry blockers for signing"): the permission at
/// every step, late answers, challenges byte for byte, the account's own events only, a replaced signer.
struct AuthPermissionTests {
  typealias Round = AuthRoundTests
  static let relay = AuthRoundTests.relay
  static let asks = AuthContext(isOwnRelay: false, hasSigner: true)
  static let allowed = AuthContext(isOwnRelay: false, rememberedAnswer: .allow, hasSigner: true)
  static let first = AuthTests.prompt(number: 1, relay: relay)
  static let second = AuthTests.prompt(number: 2, relay: relay)

  /// A machine that asked its first question and then had it withdrawn by `context`, with a round running.
  static func running(_ context: AuthContext, challenged: Bool = true) -> AuthMachine {
    var machine = AuthMachine(relay: relay, account: AuthTests.account, context: asks)
    if challenged { _ = machine.handle(.challenge("c"), now: .zero) }
    #expect(Round.plain(machine.handle(.refused, now: .zero)) == [.askUser(first)])
    _ = machine.handle(.updateContext(context), now: .zero)
    return machine
  }

  /// A machine whose first question was withdrawn and whose second is open, both on the first connection.
  static func askedTwice() -> AuthMachine {
    var machine = running(AuthContext(isOwnRelay: false, hasSigner: false))
    _ = machine.handle(.updateContext(asks), now: .zero)
    #expect(Round.plain(machine.handle(.refused, now: .zero)) == [.askUser(second)])
    return machine
  }

  /// A quote's relay hint, a stranger's relay list: any post can bring the app to a relay, and none may make it ask.
  @Test func aRelayMetOnlyInPassingIsRefusedWithoutAQuestion() {
    let passing = AuthContext(isOwnRelay: false, hasSigner: true, mayAsk: false)
    var machine = AuthMachine(relay: Self.relay, account: AuthTests.account, context: passing)
    _ = machine.handle(.challenge("c"), now: .zero)
    #expect(Round.plain(machine.handle(.refused, now: .zero)) == [.fail(AuthMachine.notPermitted)])
    #expect(Round.pending(machine) == nil)

    var known = AuthMachine(
      relay: Self.relay, account: AuthTests.account,
      context: AuthContext(isOwnRelay: false, rememberedAnswer: .allow, hasSigner: true, mayAsk: false))
    _ = known.handle(.challenge("c"), now: .zero)
    _ = known.handle(.refused, now: .zero)
    #expect(Round.pending(known) != nil, "a remembered yes still counts there")
  }

  @Test(arguments: ["waiting for a challenge", "signing", "sent"])
  func aLateNoEndsTheRoundThatRuns(_ step: String) throws {
    var machine = Self.running(Self.allowed, challenged: step != "waiting for a challenge")
    let request = Round.pending(machine)
    var event: Event?
    if step == "sent" {
      let signed = AuthTests.signed(try #require(request))
      _ = machine.handle(.signed(try #require(request).attempt, signed), now: .zero)
      event = signed
    }
    let output = machine.handle(.userAnswered(Self.first, .deny), now: .zero)
    #expect(
      output == [.rememberAnswer(Self.relay, .deny)]
        + AuthTests.refusal("AUTH declined by the user", relay: Self.relay) + [.cancelTimeout])
    // Whatever the signer or the relay still says signs, sends and replays nothing.
    if let request { #expect(machine.handle(AuthTests.answer(request), now: .zero).isEmpty) }
    if let event { #expect(machine.handle(.ok(event.id, accepted: true, reason: RelayReason("")), now: .zero).isEmpty) }
    #expect(machine.handle(.challenge("next"), now: .zero).isEmpty)
    #expect(
      Round.plain(machine.handle(.refused, now: .zero))
        == AuthTests.refusal("AUTH not permitted for this relay", relay: Self.relay))
  }

  /// The question was asked before the relay became one of the account's own: the no still ends the round, and this
  /// connection does not start another.
  @Test func aLateNoEndsTheRoundOfAnOwnRelay() {
    var machine = Self.running(Round.own)
    #expect(Round.pending(machine) != nil)
    let output = Round.plain(machine.handle(.userAnswered(Self.first, .deny), now: .zero))
    #expect(output.last == .fail("AUTH declined by the user"))
    #expect(
      Round.plain(machine.handle(.refused, now: .zero)) == [.fail("AUTH failed on this connection", forNow: true)])
  }

  @Test func aLateYesNeverAnswersALaterQuestion() {
    var machine = Self.askedTwice()
    #expect(
      Round.plain(machine.handle(.userAnswered(Self.first, .allow), now: .zero)) == [
        .rememberAnswer(Self.relay, .allow)
      ])
    // Also not when the context comes again with that yes in it.
    #expect(Round.plain(machine.handle(.updateContext(Self.allowed), now: .zero)).isEmpty)
    #expect(machine.phase == .askingUser && machine.prompt == Self.second)
    let answer = Round.plain(machine.handle(.userAnswered(Self.second, .allow), now: .zero))
    #expect(Round.signs(answer) == ["c"])
  }

  @Test func aYesToAnOlderQuestionNeverReplacesANewerNo() {
    var machine = Self.askedTwice()
    _ = machine.handle(.userAnswered(Self.second, .deny), now: .zero)
    #expect(machine.handle(.userAnswered(Self.first, .allow), now: .zero).isEmpty)
    #expect(machine.context.rememberedAnswer == .deny)
  }

  @Test func anAnswerForAnotherRelayOrAccountChangesNothing() {
    var machine = AuthMachine(relay: Self.relay, account: AuthTests.account, context: Self.asks)
    _ = machine.handle(.challenge("c"), now: .zero)
    _ = machine.handle(.refused, now: .zero)
    let other = TestSigner(label: "relaycore-auth-other").publicKey
    for prompt in [
      AuthTests.prompt(relay: RelayURL("wss://elsewhere.example")),
      AuthPrompt(relay: Self.relay, account: other, connection: 0, number: 1),
    ] {
      #expect(machine.handle(.userAnswered(prompt, .allow), now: .zero).isEmpty)
    }
    #expect(machine.context.rememberedAnswer == nil && machine.phase == .askingUser)
  }

  /// "é" as one scalar and as "e" with a combining accent: equal to Swift, two challenges to a relay.
  @Test func challengesCompareByBytes() throws {
    let composed = "caf\u{E9}"
    let decomposed = "cafe\u{301}"
    var machine = Round.signing(composed)
    let request = try #require(Round.pending(machine))
    let forged = Round.forged(
      request.template, tags: [["relay", Self.relay.string], ["challenge", decomposed]])
    #expect(machine.handle(.signed(request.attempt, forged), now: .zero).isEmpty)
    let signs = Round.signs(machine.handle(.challenge(decomposed), now: .zero))
    #expect(signs.map { Array($0.utf8) } == [Array(decomposed.utf8)])
  }

  @Test func onlyTheAccountsOwnEventIsSent() throws {
    var machine = Round.signing("c")
    let request = try #require(Round.pending(machine))
    let template = request.template
    let other = TestSigner(label: "relaycore-auth-other").sign(
      createdAt: template.createdAt, kind: template.kind, tags: template.tags, content: template.content)
    #expect(template.matches(other))
    #expect(machine.handle(.signed(request.attempt, other), now: .zero).isEmpty)
    #expect(machine.authEventIDs.isEmpty)
  }

  @Test func aReplacedSignerIsAskedAtOnceAndTheOldOnesAnswerCountsForNothing() throws {
    var machine = Round.signing("c")
    let old = try #require(Round.pending(machine))
    #expect(Round.signs(machine.handle(.signerReplaced, now: .seconds(100))) == ["c"])
    #expect(Round.plain(machine.handle(AuthTests.answer(old), now: .seconds(100))).isEmpty)
    #expect(Round.plain(machine.handle(.signingFailed(old.attempt, "gone"), now: .seconds(100))).isEmpty)
    let new = try #require(Round.pending(machine))
    let event = AuthTests.signed(new)
    #expect(Round.plain(machine.handle(.signed(new.attempt, event), now: .seconds(100))) == [.send(.auth(event))])
  }

  /// A failed round blocks its connection until the user tries again or gives another signer.
  @Test func aRetryAReplacedAndANewSignerClearAFailedRound() throws {
    for way in ["retry", "replaced", "added"] {
      var machine = Round.signing("c")
      let request = try #require(Round.pending(machine))
      _ = machine.handle(.signingFailed(request.attempt, "cancelled"), now: .zero)
      #expect(
        Round.plain(machine.handle(.refused, now: .zero)) == [.fail("AUTH failed on this connection", forNow: true)])
      switch way {
      case "retry": _ = machine.handle(.retry, now: .zero)
      case "replaced": _ = machine.handle(.signerReplaced, now: .zero)
      default:
        _ = machine.handle(.updateContext(AuthContext(isOwnRelay: true, hasSigner: false)), now: .zero)
        _ = machine.handle(.updateContext(Round.own), now: .zero)
      }
      #expect(Round.signs(machine.handle(.refused, now: .zero)) == ["c"], "\(way)")
    }
  }

  /// A key removed and added again while the relay's connection is authenticated: it stays authenticated.
  @Test func anotherSignerLeavesAnAuthenticatedConnectionAlone() throws {
    var machine = Round.signing("c")
    let request = try #require(Round.pending(machine))
    let event = AuthTests.signed(request)
    _ = machine.handle(.signed(request.attempt, event), now: .zero)
    _ = machine.handle(.ok(event.id, accepted: true, reason: RelayReason("")), now: .zero)
    _ = machine.handle(.updateContext(AuthContext(isOwnRelay: true, hasSigner: false)), now: .zero)
    _ = machine.handle(.updateContext(Round.own), now: .zero)
    #expect(Round.plain(machine.handle(.refused, now: .zero)) == [.replay])
  }
}
