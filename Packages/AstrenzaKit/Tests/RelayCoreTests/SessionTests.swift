import AstrenzaCore
import NostrKit
import NostrTestSupport
import Testing

@testable import RelayCore

struct SessionTests {
  static let relay = RelayURL("wss://session.example")
  static let account = TestSigner(label: "relaycore-session-account")
  static let filter = Filter(authors: [account.publicKey], kinds: [1])

  static func session(policy: ConnectionPolicy = .keep, own: Bool = true, signer: Bool = true) -> RelaySession {
    RelaySession(
      relay: relay, account: account.publicKey, policy: policy, auth: AuthContext(isOwnRelay: own, hasSigner: signer),
      random: SeededRandom(seed: 1))
  }

  static func sent(_ commands: [SessionCommand]) -> [ClientMessage] {
    commands.compactMap { if case .send(let message) = $0 { message } else { nil } }
  }

  @Test func aLazyRelayOpensForARequestAndSendsItOnceOpen() {
    var session = Self.session(policy: .lazy)
    #expect(session.handle(.foreground, now: .zero).isEmpty)
    let submitted = session.handle(
      .submit(RequestSpec(id: RequestID("a"), mode: .fetch, filters: [Self.filter])), now: .zero)
    #expect(submitted.contains(.open) && Self.sent(submitted).isEmpty)
    let opened = session.handle(.opened, now: .seconds(1))
    #expect(Self.sent(opened) == [.req(subscriptionID: "rc-f1", filters: [Self.filter])])
  }

  /// The signer's answer to the session's sign command.
  static func signed(_ commands: [SessionCommand]) -> (AuthAttempt, Event)? {
    for case .signAuth(let request) in commands {
      let template = request.template
      let event = account.sign(
        createdAt: template.createdAt, kind: template.kind, tags: template.tags, content: template.content)
      return (request.attempt, event)
    }
    return nil
  }

  @Test func authAfterARefusalReplaysTheRequestOnce() throws {
    var session = Self.session()
    _ = session.handle(.foreground, now: .zero)
    _ = session.handle(.opened, now: .zero)
    _ = session.handle(.received(.auth(challenge: "challenge-1")), now: .zero)
    _ = session.handle(.submit(RequestSpec(id: RequestID("a"), mode: .fetch, filters: [Self.filter])), now: .zero)
    let refused = session.handle(
      .received(.closed(subscriptionID: "rc-f1", reason: RelayReason("auth-required: please"))), now: .seconds(1))
    let (attempt, event) = try #require(Self.signed(refused))
    #expect(event.tags == [["relay", Self.relay.string], ["challenge", "challenge-1"]])
    #expect(Self.sent(session.handle(.authSigned(attempt, event), now: .seconds(1))) == [.auth(event)])
    let accepted = session.handle(
      .received(.ok(eventID: event.id, accepted: true, reason: RelayReason(""))), now: .seconds(2))
    #expect(accepted.contains(.authenticated))
    #expect(Self.sent(accepted) == [.req(subscriptionID: "rc-f1", filters: [Self.filter])])
  }

  @Test func aREQSentBeforeTheAuthAndRefusedAfterItsOKIsReplayed() throws {
    var session = Self.session()
    _ = session.handle(.foreground, now: .zero)
    _ = session.handle(.opened, now: .zero)
    _ = session.handle(.received(.auth(challenge: "c")), now: .zero)
    _ = session.handle(.submit(RequestSpec(id: RequestID("a"), mode: .fetch, filters: [Self.filter])), now: .zero)
    _ = session.handle(.submit(RequestSpec(id: RequestID("b"), mode: .fetch, filters: [Self.filter])), now: .zero)
    let refused = session.handle(
      .received(.closed(subscriptionID: "rc-f1", reason: RelayReason("auth-required: x"))), now: .zero)
    let (attempt, event) = try #require(Self.signed(refused))
    _ = session.handle(.authSigned(attempt, event), now: .zero)
    _ = session.handle(.received(.ok(eventID: event.id, accepted: true, reason: RelayReason(""))), now: .zero)
    // rc-f2 went out before the AUTH; the relay refuses it only now.
    let late = session.handle(
      .received(.closed(subscriptionID: "rc-f2", reason: RelayReason("auth-required: x"))), now: .seconds(1))
    #expect(Self.sent(late) == [.req(subscriptionID: "rc-f2", filters: [Self.filter])])
    #expect(!late.contains { if case .finished = $0 { true } else { false } })
    #expect(!late.contains { if case .signAuth = $0 { true } else { false } })
  }

  @Test func aDeadLazyRelayIsTriedOncePerBackoffStep() {
    var session = Self.session(policy: .lazy)
    var clock = ManualClock<SessionTimer>()
    var opens: [Int64] = []
    func run(_ input: SessionInput) {
      var pending = [input]
      while !pending.isEmpty {
        let output = session.handle(pending.removeFirst(), now: clock.now)
        for command in output {
          switch command {
          case .schedule(let timer, let at): clock.schedule(timer, at: at)
          case .cancel(let timer): clock.cancel(timer)
          case .open:
            opens.append(clock.now.milliseconds)
            pending.append(.closed(code: nil))  // The relay is dead: every attempt fails at once.
          default: break
          }
        }
      }
    }
    func advance(to instant: Instant) {
      while let timer = clock.popNext(notAfter: instant) { run(.timer(timer)) }
      _ = clock.advance(to: instant)
    }
    run(.foreground)
    // 20 fetches in 200 ms, as a caller retrying on `interrupted` would send them.
    for index in 0..<20 {
      advance(to: Instant(milliseconds: Int64(index) * 10))
      run(.submit(RequestSpec(id: RequestID("f\(index)"), mode: .fetch, filters: [Self.filter])))
    }
    #expect(opens == [0], "one attempt, then the backoff: \(opens)")
    // The pending reconnect still fires at the first backoff step (1 s, ±20 %).
    advance(to: .seconds(2))
    #expect(opens.count == 2, "\(opens)")
    #expect((800...1200).contains(opens.last ?? 0))
  }

  @Test func theAuthContextCanBeUpdated() {
    var session = Self.session(own: false)
    _ = session.handle(.authContext(AuthContext(isOwnRelay: true, hasSigner: true)), now: .zero)
    #expect(session.auth.context.isOwnRelay)
  }

  @Test func theAuthTimeoutsAreConfigured() {
    var session = RelaySession(
      relay: Self.relay, account: Self.account.publicKey, policy: .keep,
      auth: AuthContext(isOwnRelay: true, hasSigner: true),
      random: SeededRandom(seed: 1), authConfig: AuthConfig(timeout: .seconds(7), signingTimeout: .seconds(40)))
    _ = session.handle(.foreground, now: .zero)
    _ = session.handle(.opened, now: .zero)
    _ = session.handle(.submit(RequestSpec(id: RequestID("a"), mode: .fetch, filters: [Self.filter])), now: .zero)
    // A refusal before any challenge waits for one with the relay timeout ...
    let refused = session.handle(
      .received(.closed(subscriptionID: "rc-f1", reason: RelayReason("auth-required: x"))), now: .seconds(1))
    #expect(refused.contains(.schedule(.auth, at: .seconds(8))))
    // ... and the signer gets the signing timeout.
    let challenged = session.handle(.received(.auth(challenge: "c")), now: .seconds(2))
    #expect(challenged.contains(.schedule(.auth, at: .seconds(42))))
  }

  @Test func aReadOnlyAccountReportsTheRouteAndEndsTheRequest() {
    var session = Self.session(signer: false)
    _ = session.handle(.foreground, now: .zero)
    _ = session.handle(.opened, now: .zero)
    _ = session.handle(.received(.auth(challenge: "c")), now: .zero)
    _ = session.handle(.submit(RequestSpec(id: RequestID("a"), mode: .fetch, filters: [Self.filter])), now: .zero)
    let refused = session.handle(
      .received(.closed(subscriptionID: "rc-f1", reason: RelayReason("auth-required: x"))), now: .zero)
    #expect(refused.contains(.routeCannotServe(Self.relay, reason: "AUTH required without a signer")))
    #expect(refused.contains(.finished(RequestID("a"), RequestOutcome(ends: [.refused("AUTH needs a signer")]))))
    #expect(Self.sent(refused).isEmpty)
  }

  /// Nothing at all came since the question: the socket is asked. A relay that says anything meanwhile is only slow.
  @Test(arguments: [nil, RelayMessage.notice("busy")])
  func aQuestionThatRunsOutOfTimeAsksASilentSocketForASign(said: RelayMessage?) {
    var session = Self.session()
    _ = session.handle(.foreground, now: .zero)
    _ = session.handle(.opened, now: .zero)
    let asked = Instant.seconds(5)
    _ = session.handle(.submit(RequestSpec(id: RequestID("a"), mode: .fetch, filters: [Self.filter])), now: asked)
    if let said { _ = session.handle(.received(said), now: .seconds(9)) }
    let late = session.handle(.timer(.request(.eoseIdle(subscriptionID: "rc-f1"))), now: .seconds(17))
    #expect(late.contains(.finished(RequestID("a"), RequestOutcome(ends: [.timedOut]))))
    #expect(late.contains(.sendPing) == (said == nil))
    #expect(late.contains(.schedule(.connection(.signOfLife), at: .seconds(27))) == (said == nil))
  }

  @Test func answersCountTowardsHealth() {
    var session = Self.session()
    _ = session.handle(.foreground, now: .zero)
    _ = session.handle(.opened, now: .zero)
    _ = session.handle(.submit(RequestSpec(id: RequestID("a"), mode: .fetch, filters: [Self.filter])), now: .zero)
    _ = session.handle(.received(.eose(subscriptionID: "rc-f1", hints: nil)), now: .seconds(1))
    let healthy = session.handle(.timer(.connection(.healthy)), now: .seconds(30))
    #expect(healthy == [.health(.healthy)])
  }

  @Test func aDisconnectInterruptsFetchesAndReconnectResendsStreams() {
    var session = Self.session()
    _ = session.handle(.foreground, now: .zero)
    _ = session.handle(.opened, now: .zero)
    _ = session.handle(.submit(RequestSpec(id: RequestID("live"), mode: .stream, filters: [Self.filter])), now: .zero)
    _ = session.handle(.submit(RequestSpec(id: RequestID("page"), mode: .fetch, filters: [Self.filter])), now: .zero)
    let down = session.handle(.closed(code: 1006), now: .seconds(1))
    #expect(down.contains(.finished(RequestID("page"), RequestOutcome(ends: [.interrupted]))))
    #expect(down.contains { if case .schedule(.connection(.reconnect), _) = $0 { true } else { false } })
    let up = session.handle(.opened, now: .seconds(1))
    #expect(up.isEmpty, "the transport only opens after the reconnect timer")
  }
}
