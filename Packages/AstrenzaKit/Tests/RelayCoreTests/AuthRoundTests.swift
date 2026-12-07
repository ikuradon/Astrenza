import AstrenzaCore
import NostrKit
import NostrTestSupport
import Testing

@testable import RelayCore

/// One AUTH round against stale and mismatched answers, its timeouts, the per-connection latch and context updates.
struct AuthRoundTests {
  static let relay = RelayURL("wss://auth-round.example")
  static let own = AuthContext(isOwnRelay: true, hasSigner: true)

  static func template(_ challenge: String) -> AuthTemplate { AuthTemplate(relay: relay, challenge: challenge) }

  static func signed(_ challenge: String, kind: Int = 22242, relay: RelayURL = relay) -> Event {
    AuthTests.signer.sign(
      createdAt: 1_700_000_000, kind: kind, tags: AuthTemplate(relay: relay, challenge: challenge).tags, content: "")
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
    var machine = AuthMachine(relay: relay, context: context)
    _ = machine.handle(.challenge(challenge), now: .zero)
    _ = machine.handle(.refused, now: .zero)
    return machine
  }

  @Test func aNewChallengeWhileSigningSignsAgainAndTheOldSignatureIsIgnored() {
    var machine = Self.signing("c1")
    #expect(Self.plain(machine.handle(.challenge("c2"), now: .zero)) == [.sign(Self.template("c2"))])
    #expect(Self.plain(machine.handle(.signed(Self.signed("c1")), now: .zero)).isEmpty)
    #expect(machine.phase == .signing(challenge: "c2"))
    let fresh = Self.signed("c2")
    #expect(Self.plain(machine.handle(.signed(fresh), now: .zero)) == [.send(.auth(fresh))])
    // The same challenge again is not a new round.
    var same = Self.signing("c1")
    #expect(Self.plain(same.handle(.challenge("c1"), now: .zero)).isEmpty)
  }

  @Test func aSignatureFromAnEarlierConnectionIsIgnored() {
    var machine = Self.signing("c1")
    _ = machine.handle(.disconnected, now: .zero)
    _ = machine.handle(.challenge("c2"), now: .zero)
    #expect(Self.plain(machine.handle(.refused, now: .zero)) == [.sign(Self.template("c2"))])
    #expect(Self.plain(machine.handle(.signed(Self.signed("c1")), now: .zero)).isEmpty)
    #expect(Self.plain(machine.handle(.signingFailed(Self.template("c1"), "late"), now: .zero)).isEmpty)
    #expect(machine.phase == .signing(challenge: "c2"))
    let fresh = Self.signed("c2")
    #expect(Self.plain(machine.handle(.signed(fresh), now: .zero)) == [.send(.auth(fresh))])
  }

  @Test func onlyAnEventMatchingThePendingTemplateIsSent() {
    var machine = Self.signing("c")
    #expect(Self.plain(machine.handle(.signed(Self.signed("c", kind: 1)), now: .zero)).isEmpty)
    let elsewhere = Self.signed("c", relay: RelayURL("wss://elsewhere.example"))
    #expect(Self.plain(machine.handle(.signed(elsewhere), now: .zero)).isEmpty)
    #expect(machine.phase == .signing(challenge: "c"))
    #expect(machine.authEventIDs.isEmpty)
  }

  @Test func signingHasItsOwnLongerTimeout() {
    var machine = AuthMachine(relay: Self.relay, context: Self.own)
    machine.signingTimeout = .seconds(300)
    _ = machine.handle(.challenge("c"), now: .zero)
    #expect(machine.handle(.refused, now: .seconds(1)).contains(.scheduleTimeout(at: .seconds(301))))
    #expect(machine.phase == .signing(challenge: "c"))
    #expect(
      machine.handle(.signed(Self.signed("c")), now: .seconds(40)).contains(.scheduleTimeout(at: .seconds(70))))
  }

  @Test func aFailedRoundIsNotRetriedOnTheSameConnection() {
    for failure in ["ok false", "timeout", "signer"] {
      var machine = Self.signing("c")
      switch failure {
      case "ok false":
        let event = Self.signed("c")
        _ = machine.handle(.signed(event), now: .zero)
        _ = machine.handle(.ok(event.id, accepted: false, reason: RelayReason("invalid: no")), now: .zero)
      case "timeout": _ = machine.handle(.timeout, now: .seconds(500))
      default: _ = machine.handle(.signingFailed(Self.template("c"), "cancelled"), now: .zero)
      }
      #expect(
        Self.plain(machine.handle(.refused, now: .zero)) == [.fail("AUTH failed on this connection")], "\(failure)")
      #expect(Self.plain(machine.handle(.challenge("c2"), now: .zero)).isEmpty, "\(failure)")
      _ = machine.handle(.disconnected, now: .zero)
      _ = machine.handle(.challenge("c3"), now: .zero)
      #expect(Self.plain(machine.handle(.refused, now: .zero)) == [.sign(Self.template("c3"))], "\(failure)")
    }
  }

  @Test func aRefusalAnsweredAfterTheAuthOKIsReplayedWithoutANewRound() {
    var machine = Self.signing("c")
    let event = Self.signed("c")
    _ = machine.handle(.signed(event), now: .zero)
    _ = machine.handle(.ok(event.id, accepted: true, reason: RelayReason("")), now: .zero)
    // A REQ sent before the AUTH, refused only now: replayed (the request machine replays each message once).
    #expect(Self.plain(machine.handle(.refused, now: .zero)) == [.replay])
    #expect(machine.phase == .authenticated)
  }

  @Test func theContextCanChangeDuringTheSession() {
    // A relay dropped from the own list, with no remembered answer: the round in progress stops.
    var machine = Self.signing("c")
    let dropped = AuthContext(isOwnRelay: false, hasSigner: true)
    #expect(Self.plain(machine.handle(.updateContext(dropped), now: .zero)) == [.fail("AUTH no longer permitted")])
    #expect(machine.phase == .idle)
    #expect(Self.plain(machine.handle(.refused, now: .zero)) == [.askUser(Self.relay)])
    // An answer given elsewhere settles the open question.
    let allowed = AuthContext(isOwnRelay: false, rememberedAnswer: .allow, hasSigner: true)
    #expect(Self.plain(machine.handle(.updateContext(allowed), now: .zero)) == [.sign(Self.template("c"))])
    // A revoked answer: later refusals are not answered.
    var revoked = Self.signing("c", context: allowed)
    let denied = AuthContext(isOwnRelay: false, rememberedAnswer: .deny, hasSigner: true)
    _ = revoked.handle(.updateContext(denied), now: .zero)
    #expect(Self.plain(revoked.handle(.refused, now: .zero)) == [.fail("AUTH not permitted for this relay")])
    // A signer added to a read-only account.
    var readOnly = Self.signing("c", context: AuthContext(isOwnRelay: true, hasSigner: false))
    #expect(readOnly.phase == .cannotServe)
    _ = readOnly.handle(.updateContext(Self.own), now: .zero)
    #expect(Self.plain(readOnly.handle(.refused, now: .zero)) == [.sign(Self.template("c"))])
  }

  @Test func aNewQuestionAfterAnAnswerOnlyQuestionIsAnsweredForReal() {
    let other = AuthContext(isOwnRelay: false, hasSigner: true)
    var machine = AuthMachine(relay: Self.relay, context: other)
    _ = machine.handle(.challenge("c1"), now: .zero)
    #expect(Self.plain(machine.handle(.refused, now: .zero)) == [.askUser(Self.relay)])
    // The connection drops with the question open: its answer would only be remembered.
    _ = machine.handle(.disconnected, now: .zero)
    // The relay becomes an own relay (the next refusal signs), then stops being one (the round stops).
    _ = machine.handle(.updateContext(Self.own), now: .zero)
    _ = machine.handle(.challenge("c2"), now: .zero)
    #expect(Self.plain(machine.handle(.refused, now: .zero)) == [.sign(Self.template("c2"))])
    #expect(Self.plain(machine.handle(.updateContext(other), now: .zero)) == [.fail("AUTH no longer permitted")])
    // A new question on this connection: the user's answer applies to it.
    #expect(Self.plain(machine.handle(.refused, now: .zero)) == [.askUser(Self.relay)])
    #expect(
      Self.plain(machine.handle(.userAnswered(.allow), now: .zero)) == [
        .rememberAnswer(Self.relay, .allow), .sign(Self.template("c2")),
      ])
  }
}
