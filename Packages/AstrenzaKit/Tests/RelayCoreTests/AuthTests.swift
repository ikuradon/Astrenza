import AstrenzaCore
import NostrKit
import NostrTestSupport
import Testing

@testable import RelayCore

struct AuthTests {
  static let relay = RelayURL("wss://auth.example")
  static let signer = TestSigner(label: "relaycore-auth-account")
  static let account = signer.publicKey

  /// The event a well-behaved signer returns for a request.
  static func signed(_ request: AuthRequest) -> Event {
    let template = request.template
    return signer.sign(
      createdAt: template.createdAt, kind: template.kind, tags: template.tags, content: template.content)
  }

  /// The signer's answer to a request.
  static func answer(_ request: AuthRequest) -> AuthMachine.Input { .signed(request.attempt, signed(request)) }

  static func request(_ commands: [AuthMachine.Command]) -> AuthRequest? {
    commands.lazy.compactMap { if case .sign(let request) = $0 { request } else { nil } }.first
  }

  static func template(_ commands: [AuthMachine.Command]) -> AuthTemplate? { request(commands)?.template }

  /// The `number`-th question a machine asks, on this connection.
  static func prompt(_ connection: Int = 0, number: Int = 1, relay: RelayURL = relay) -> AuthPrompt {
    AuthPrompt(relay: relay, account: account, connection: connection, number: number)
  }

  /// What a machine says when the user or the relay refused.
  static func refusal(_ reason: String, relay: RelayURL = relay) -> [AuthMachine.Command] {
    [.routeCannotServe(relay, reason: reason), .fail(reason)]
  }

  @Test func aChallengeAloneNeverAnswersOrPrompts() {
    for context in [
      AuthContext(isOwnRelay: true, hasSigner: true), AuthContext(isOwnRelay: false, hasSigner: true),
      AuthContext(isOwnRelay: false, rememberedAnswer: .allow, hasSigner: true),
      AuthContext(isOwnRelay: false, hasSigner: false),
    ] {
      var machine = AuthMachine(relay: Self.relay, account: AuthTests.account, context: context)
      #expect(machine.handle(.challenge("c1")).isEmpty)
      #expect(machine.handle(.challenge("c2")).isEmpty)
      #expect(machine.phase == .idle)
      #expect(machine.challenge == "c2")
    }
  }

  @Test func anOwnRelayAuthenticatesSilentlyWithTheLatestChallengeAndReplaysOnce() throws {
    var machine = AuthMachine(
      relay: Self.relay, account: AuthTests.account, context: AuthContext(isOwnRelay: true, hasSigner: true))
    _ = machine.handle(.challenge("old"))
    _ = machine.handle(.challenge("latest"))
    let refused = machine.handle(.refused)
    let request = try #require(Self.request(refused))
    #expect(refused == [.sign(request)])
    #expect(request.template.challenge == "latest")
    // More refusals while signing are held with the first.
    #expect(machine.handle(.refused).isEmpty)
    let event = Self.signed(request)
    #expect(event.tags == [["relay", "wss://auth.example"], ["challenge", "latest"]])
    #expect(event.kind == 22242)
    #expect(machine.handle(.signed(request.attempt, event)) == [.send(.auth(event))])
    #expect(machine.handle(.ok(event.id, accepted: true, reason: RelayReason(""))) == [.authenticated, .replay])
    #expect(machine.phase == .authenticated)
    // A second OK for the same event does not replay again.
    #expect(machine.handle(.ok(event.id, accepted: true, reason: RelayReason(""))).isEmpty)
  }

  @Test func aRememberedYesAuthenticatesSilently() {
    var machine = AuthMachine(
      relay: Self.relay, account: AuthTests.account,
      context: AuthContext(isOwnRelay: false, rememberedAnswer: .allow, hasSigner: true))
    _ = machine.handle(.challenge("c"))
    #expect(Self.template(machine.handle(.refused))?.challenge == "c")
  }

  @Test func anUnknownRelayAsksOnceAndRemembersTheAnswer() {
    var machine = AuthMachine(
      relay: Self.relay, account: AuthTests.account, context: AuthContext(isOwnRelay: false, hasSigner: true))
    _ = machine.handle(.challenge("c"))
    #expect(machine.handle(.refused) == [.askUser(Self.prompt())])
    #expect(machine.handle(.refused).isEmpty, "asked once")
    let answer = machine.handle(.userAnswered(Self.prompt(), .allow))
    #expect(answer.first == .rememberAnswer(Self.relay, .allow))
    #expect(answer.count == 2 && Self.template(answer)?.challenge == "c")
    #expect(machine.context.rememberedAnswer == .allow)
  }

  @Test func aNoNeverAuthenticatesAndIsRemembered() {
    var machine = AuthMachine(
      relay: Self.relay, account: AuthTests.account, context: AuthContext(isOwnRelay: false, hasSigner: true))
    _ = machine.handle(.challenge("c"))
    _ = machine.handle(.refused)
    #expect(
      machine.handle(.userAnswered(Self.prompt(), .deny))
        == [.rememberAnswer(Self.relay, .deny)] + Self.refusal("AUTH declined by the user"))
    #expect(machine.handle(.refused) == Self.refusal("AUTH not permitted for this relay"))
    var remembered = AuthMachine(
      relay: Self.relay, account: AuthTests.account,
      context: AuthContext(isOwnRelay: false, rememberedAnswer: .deny, hasSigner: true))
    _ = remembered.handle(.challenge("c"))
    #expect(remembered.handle(.refused) == Self.refusal("AUTH not permitted for this relay"))
  }

  @Test func withoutASignerTheRelayCannotServeTheAccount() {
    var machine = AuthMachine(
      relay: Self.relay, account: AuthTests.account, context: AuthContext(isOwnRelay: true, hasSigner: false))
    _ = machine.handle(.challenge("c"))
    #expect(machine.handle(.refused) == AuthSignerTests.cannotServe(Self.relay))
    #expect(machine.phase == .cannotServe)
    #expect(machine.handle(.refused) == AuthSignerTests.cannotServe(Self.relay))
  }

  @Test func aRefusalBeforeAnyChallengeWaitsForOne() {
    var machine = AuthMachine(
      relay: Self.relay, account: AuthTests.account, context: AuthContext(isOwnRelay: true, hasSigner: true))
    #expect(machine.handle(.refused).isEmpty)
    #expect(machine.phase == .awaitingChallenge)
    #expect(Self.template(machine.handle(.challenge("late")))?.challenge == "late")
  }

  @Test func aRejectedAuthEndsTheHeldMessages() throws {
    var machine = AuthMachine(
      relay: Self.relay, account: AuthTests.account, context: AuthContext(isOwnRelay: true, hasSigner: true))
    _ = machine.handle(.challenge("c"))
    let request = try #require(Self.request(machine.handle(.refused)))
    let event = Self.signed(request)
    _ = machine.handle(.signed(request.attempt, event))
    #expect(
      machine.handle(.ok(event.id, accepted: false, reason: RelayReason("invalid: bad challenge")))
        == Self.refusal("AUTH refused: invalid: bad challenge"))
    #expect(machine.handle(.signingFailed(request.attempt, "x")).isEmpty)
  }

  @Test func aRefusalAfterAuthenticationIsReplayedWithoutASecondRound() throws {
    var machine = AuthMachine(
      relay: Self.relay, account: AuthTests.account, context: AuthContext(isOwnRelay: true, hasSigner: true))
    _ = machine.handle(.challenge("c"))
    let request = try #require(Self.request(machine.handle(.refused)))
    let event = Self.signed(request)
    _ = machine.handle(.signed(request.attempt, event))
    _ = machine.handle(.ok(event.id, accepted: true, reason: RelayReason("")))
    #expect(machine.handle(.refused) == [.replay])
  }

  @Test func aDisconnectForgetsTheChallengeAndAPendingQuestionOnlyRemembers() {
    var machine = AuthMachine(
      relay: Self.relay, account: AuthTests.account, context: AuthContext(isOwnRelay: false, hasSigner: true))
    _ = machine.handle(.challenge("c"))
    _ = machine.handle(.refused)
    _ = machine.handle(.disconnected)
    #expect(machine.challenge == nil)
    // The answer arrives after the connection went away: remembered, but nothing is signed without a new refusal.
    #expect(machine.handle(.userAnswered(Self.prompt(), .allow)) == [.rememberAnswer(Self.relay, .allow)])
    #expect(machine.handle(.challenge("next")).isEmpty)
    #expect(Self.template(machine.handle(.refused))?.challenge == "next")
  }

  @Test func aSignedEventArrivingAfterADisconnectIsDropped() throws {
    var machine = AuthMachine(
      relay: Self.relay, account: AuthTests.account, context: AuthContext(isOwnRelay: true, hasSigner: true))
    _ = machine.handle(.challenge("c"))
    let request = try #require(Self.request(machine.handle(.refused)))
    _ = machine.handle(.disconnected)
    #expect(machine.handle(Self.answer(request)).isEmpty)
  }
}

extension AuthMachine {
  /// The transitions without the timeout bookkeeping, at time zero (the timeout has its own test).
  fileprivate mutating func handle(_ input: Input) -> [Command] {
    handle(input, now: .zero).filter { command in
      switch command {
      case .scheduleTimeout, .cancelTimeout: false
      default: true
      }
    }
  }
}

struct AuthTimeoutTests {
  static let relay = RelayURL("wss://auth-timeout.example")

  @Test func heldMessagesEndWhenNoChallengeArrives() {
    var machine = AuthMachine(
      relay: Self.relay, account: AuthTests.account, context: AuthContext(isOwnRelay: true, hasSigner: true))
    #expect(machine.handle(.refused, now: .seconds(1)) == [.scheduleTimeout(at: .seconds(31))])
    #expect(machine.handle(.timeout, now: .seconds(31)) == [.fail("AUTH timed out", forNow: true)])
    #expect(machine.phase == .failed(forNow: true))
  }

  @Test func theTimeoutMovesWithEachWaitAndStopsWhenDone() throws {
    var machine = AuthMachine(
      relay: Self.relay, account: AuthTests.account, context: AuthContext(isOwnRelay: true, hasSigner: true))
    _ = machine.handle(.challenge("c"), now: .zero)
    let signing = machine.handle(.refused, now: .seconds(2))
    #expect(signing.contains(.scheduleTimeout(at: .seconds(122))))  // The signer's own, longer timeout.
    let request = try #require(AuthTests.request(signing))
    let event = AuthTests.signed(request)
    #expect(
      machine.handle(.signed(request.attempt, event), now: .seconds(5)).contains(.scheduleTimeout(at: .seconds(35))))
    let done = machine.handle(.ok(event.id, accepted: true, reason: RelayReason("")), now: .seconds(6))
    #expect(done == [.authenticated, .replay, .cancelTimeout])
    #expect(machine.handle(.timeout, now: .seconds(35)).isEmpty)
  }

  @Test func theUserIsNotTimedOut() {
    var machine = AuthMachine(
      relay: Self.relay, account: AuthTests.account, context: AuthContext(isOwnRelay: false, hasSigner: true))
    #expect(machine.handle(.refused, now: .zero) == [.askUser(AuthTests.prompt(relay: Self.relay))])
    #expect(machine.handle(.timeout, now: .seconds(3600)).isEmpty)
  }
}
