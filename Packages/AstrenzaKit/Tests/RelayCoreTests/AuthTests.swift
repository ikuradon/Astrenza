import NostrKit
import NostrTestSupport
import Testing

@testable import RelayCore

struct AuthTests {
  static let relay = RelayURL("wss://auth.example")
  static let signer = TestSigner(label: "relaycore-auth-account")

  static func signed(_ template: AuthTemplate, at createdAt: Int64 = 1_700_000_000) -> Event {
    signer.sign(createdAt: createdAt, kind: template.kind, tags: template.tags, content: template.content)
  }

  static func template(_ commands: [AuthMachine.Command]) -> AuthTemplate? {
    commands.lazy.compactMap { if case .sign(let template) = $0 { template } else { nil } }.first
  }

  @Test func aChallengeAloneNeverAnswersOrPrompts() {
    for context in [
      AuthContext(isOwnRelay: true, hasSigner: true), AuthContext(isOwnRelay: false, hasSigner: true),
      AuthContext(isOwnRelay: false, rememberedAnswer: .allow, hasSigner: true),
      AuthContext(isOwnRelay: false, hasSigner: false),
    ] {
      var machine = AuthMachine(relay: Self.relay, context: context)
      #expect(machine.handle(.challenge("c1")).isEmpty)
      #expect(machine.handle(.challenge("c2")).isEmpty)
      #expect(machine.phase == .idle)
      #expect(machine.challenge == "c2")
    }
  }

  @Test func anOwnRelayAuthenticatesSilentlyWithTheLatestChallengeAndReplaysOnce() {
    var machine = AuthMachine(relay: Self.relay, context: AuthContext(isOwnRelay: true, hasSigner: true))
    _ = machine.handle(.challenge("old"))
    _ = machine.handle(.challenge("latest"))
    let refused = machine.handle(.refused)
    #expect(refused == [.sign(AuthTemplate(relay: Self.relay, challenge: "latest"))])
    // More refusals while signing are held with the first.
    #expect(machine.handle(.refused).isEmpty)
    let event = Self.signed(AuthTemplate(relay: Self.relay, challenge: "latest"))
    #expect(event.tags == [["relay", "wss://auth.example"], ["challenge", "latest"]])
    #expect(event.kind == 22242)
    #expect(machine.handle(.signed(event)) == [.send(.auth(event))])
    #expect(machine.handle(.ok(event.id, accepted: true, reason: RelayReason(""))) == [.authenticated, .replay])
    #expect(machine.phase == .authenticated)
    // A second OK for the same event does not replay again.
    #expect(machine.handle(.ok(event.id, accepted: true, reason: RelayReason(""))).isEmpty)
  }

  @Test func aRememberedYesAuthenticatesSilently() {
    var machine = AuthMachine(
      relay: Self.relay, context: AuthContext(isOwnRelay: false, rememberedAnswer: .allow, hasSigner: true))
    _ = machine.handle(.challenge("c"))
    #expect(Self.template(machine.handle(.refused))?.challenge == "c")
  }

  @Test func anUnknownRelayAsksOnceAndRemembersTheAnswer() {
    var machine = AuthMachine(relay: Self.relay, context: AuthContext(isOwnRelay: false, hasSigner: true))
    _ = machine.handle(.challenge("c"))
    #expect(machine.handle(.refused) == [.askUser(Self.relay)])
    #expect(machine.handle(.refused).isEmpty, "asked once")
    let answer = machine.handle(.userAnswered(.allow))
    #expect(
      answer == [.rememberAnswer(Self.relay, .allow), .sign(AuthTemplate(relay: Self.relay, challenge: "c"))])
    #expect(machine.context.rememberedAnswer == .allow)
  }

  @Test func aNoNeverAuthenticatesAndIsRemembered() {
    var machine = AuthMachine(relay: Self.relay, context: AuthContext(isOwnRelay: false, hasSigner: true))
    _ = machine.handle(.challenge("c"))
    _ = machine.handle(.refused)
    #expect(
      machine.handle(.userAnswered(.deny))
        == [.rememberAnswer(Self.relay, .deny), .fail("AUTH declined by the user")])
    #expect(machine.handle(.refused) == [.fail("AUTH not permitted for this relay")])
    var remembered = AuthMachine(
      relay: Self.relay, context: AuthContext(isOwnRelay: false, rememberedAnswer: .deny, hasSigner: true))
    _ = remembered.handle(.challenge("c"))
    #expect(remembered.handle(.refused) == [.fail("AUTH not permitted for this relay")])
  }

  @Test func withoutASignerTheRelayCannotServeTheAccount() {
    var machine = AuthMachine(relay: Self.relay, context: AuthContext(isOwnRelay: true, hasSigner: false))
    _ = machine.handle(.challenge("c"))
    #expect(
      machine.handle(.refused) == [
        .routeCannotServe(Self.relay, reason: "AUTH required without a signer"), .fail("AUTH needs a signer"),
      ])
    #expect(machine.phase == .cannotServe)
    #expect(machine.handle(.refused) == [.fail("AUTH needs a signer")])
  }

  @Test func aRefusalBeforeAnyChallengeWaitsForOne() {
    var machine = AuthMachine(relay: Self.relay, context: AuthContext(isOwnRelay: true, hasSigner: true))
    #expect(machine.handle(.refused).isEmpty)
    #expect(machine.phase == .awaitingChallenge)
    #expect(Self.template(machine.handle(.challenge("late")))?.challenge == "late")
  }

  @Test func aRejectedAuthEndsTheHeldMessages() {
    var machine = AuthMachine(relay: Self.relay, context: AuthContext(isOwnRelay: true, hasSigner: true))
    _ = machine.handle(.challenge("c"))
    let event = Self.signed(Self.template(machine.handle(.refused)) ?? AuthTemplate(relay: Self.relay, challenge: ""))
    _ = machine.handle(.signed(event))
    #expect(
      machine.handle(.ok(event.id, accepted: false, reason: RelayReason("invalid: bad challenge")))
        == [.fail("AUTH refused: invalid: bad challenge")])
    #expect(machine.handle(.signingFailed("x")).isEmpty)
  }

  @Test func aRefusalAfterAuthenticationIsNotAnsweredAgain() {
    var machine = AuthMachine(relay: Self.relay, context: AuthContext(isOwnRelay: true, hasSigner: true))
    _ = machine.handle(.challenge("c"))
    let event = Self.signed(Self.template(machine.handle(.refused)) ?? AuthTemplate(relay: Self.relay, challenge: ""))
    _ = machine.handle(.signed(event))
    _ = machine.handle(.ok(event.id, accepted: true, reason: RelayReason("")))
    #expect(machine.handle(.refused) == [.fail("refused after AUTH")])
  }

  @Test func aDisconnectForgetsTheChallengeAndAPendingQuestionOnlyRemembers() {
    var machine = AuthMachine(relay: Self.relay, context: AuthContext(isOwnRelay: false, hasSigner: true))
    _ = machine.handle(.challenge("c"))
    _ = machine.handle(.refused)
    _ = machine.handle(.disconnected)
    #expect(machine.challenge == nil)
    // The answer arrives after the connection went away: remembered, but nothing is signed without a new refusal.
    #expect(machine.handle(.userAnswered(.allow)) == [.rememberAnswer(Self.relay, .allow)])
    #expect(machine.handle(.challenge("next")).isEmpty)
    #expect(Self.template(machine.handle(.refused))?.challenge == "next")
  }

  @Test func aSignedEventArrivingAfterADisconnectIsDropped() {
    var machine = AuthMachine(relay: Self.relay, context: AuthContext(isOwnRelay: true, hasSigner: true))
    _ = machine.handle(.challenge("c"))
    let template = Self.template(machine.handle(.refused))
    _ = machine.handle(.disconnected)
    #expect(machine.handle(.signed(Self.signed(template ?? AuthTemplate(relay: Self.relay, challenge: "")))).isEmpty)
  }
}
